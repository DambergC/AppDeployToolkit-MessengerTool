-- Run as a DBA against an existing application database, as one batch.
-- Existing messages publish immediately; their creation and expiry times are unchanged.
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'dbo.ToastMessage', N'U') IS NULL
        OR OBJECT_ID(N'dbo.usp_GetPendingToast', N'P') IS NULL
        OR OBJECT_ID(N'dbo.usp_QueueToastMessage', N'P') IS NULL
        THROW 50001, 'The toast message table and queue/poll procedures must exist.', 1;

    IF COL_LENGTH(N'dbo.ToastMessage', N'PublishUtc') IS NULL
        ALTER TABLE dbo.ToastMessage ADD PublishUtc datetime2(7) NULL;
    IF OBJECT_ID(N'dbo.CK_ToastMessage_Publication', N'C') IS NULL
        EXEC sys.sp_executesql N'ALTER TABLE dbo.ToastMessage WITH CHECK ADD
            CONSTRAINT CK_ToastMessage_Publication CHECK
            (PublishUtc IS NULL OR (PublishUtc >= CreatedUtc AND ExpiresUtc > PublishUtc));';

    EXEC sys.sp_executesql N'
ALTER PROCEDURE dbo.usp_GetPendingToast
    @ComputerName nvarchar(256),
    @MessageId bigint = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT m.MessageId, m.Title, m.Subtitle, m.Body, m.AcknowledgeButtonText,
           m.RepeatIntervalSeconds, m.RepeatCount, m.ExpiresUtc
    FROM dbo.ToastMessage AS m
    INNER JOIN dbo.ToastGroup AS g ON g.GroupId = m.GroupId AND g.IsActive = 1
    INNER JOIN dbo.ToastClientGroup AS cg ON cg.GroupId = m.GroupId
    INNER JOIN dbo.ToastClient AS c ON c.ClientId = cg.ClientId
    WHERE c.ComputerName = @ComputerName AND c.IsActive = 1
      AND m.IsCancelled = 0
      AND (m.PublishUtc IS NULL OR m.PublishUtc <= SYSUTCDATETIME())
      AND m.ExpiresUtc > SYSUTCDATETIME()
      AND (@MessageId IS NULL OR m.MessageId = @MessageId)
    ORDER BY m.MessageId;
END;
';

    EXEC sys.sp_executesql N'
ALTER PROCEDURE dbo.usp_QueueToastMessage
    @GroupName nvarchar(128),
    @Title nvarchar(200),
    @Body nvarchar(4000),
    @Subtitle nvarchar(200) = NULL,
    @AcknowledgeButtonText nvarchar(200) = N''Stäng'',
    @ExpiresUtc datetime2(7) = NULL,
    @ActiveDuration int = NULL,
    @DurationUnit varchar(10) = NULL,
    @RepeatIntervalSeconds int = NULL,
    @RepeatCount int = NULL,
    @PublishUtc datetime2(7) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @GroupName = NULLIF(LTRIM(RTRIM(@GroupName)), N'''');
    IF @GroupName IS NULL OR NULLIF(LTRIM(RTRIM(@Title)), N'''') IS NULL
        OR NULLIF(LTRIM(RTRIM(@Body)), N'''') IS NULL
        THROW 50002, ''GroupName, Title, and Body must not be empty.'', 1;

    SET @Subtitle = NULLIF(LTRIM(RTRIM(@Subtitle)), N'''');
    SET @AcknowledgeButtonText = COALESCE(NULLIF(LTRIM(RTRIM(@AcknowledgeButtonText)), N''''), N''Stäng'');
    IF @AcknowledgeButtonText COLLATE Latin1_General_100_CI_AS = N''Timeout''
        THROW 50012, ''AcknowledgeButtonText must not be Timeout because it is reserved by the prompt.'', 1;

    IF (@ExpiresUtc IS NOT NULL AND (@ActiveDuration IS NOT NULL OR @DurationUnit IS NOT NULL))
        OR (@ExpiresUtc IS NULL AND (@ActiveDuration IS NULL OR @DurationUnit IS NULL))
        THROW 50003, ''Specify exactly one of ExpiresUtc or ActiveDuration together with DurationUnit.'', 1;
    IF @ActiveDuration IS NOT NULL AND @ActiveDuration <= 0
        THROW 50004, ''ActiveDuration must be a positive integer.'', 1;
    IF @DurationUnit IS NOT NULL AND @DurationUnit COLLATE Latin1_General_100_BIN2 NOT IN (''Days'', ''Hours'', ''Minutes'')
        THROW 50005, ''DurationUnit must be Days, Hours, or Minutes.'', 1;

    IF (@RepeatIntervalSeconds IS NULL AND @RepeatCount IS NOT NULL)
        OR (@RepeatIntervalSeconds IS NOT NULL AND @RepeatCount IS NULL)
        THROW 50006, ''RepeatIntervalSeconds and RepeatCount must both be provided.'', 1;
    IF @RepeatIntervalSeconds IS NOT NULL AND @RepeatIntervalSeconds <= 0
        THROW 50007, ''RepeatIntervalSeconds must be greater than zero.'', 1;
    IF @RepeatCount IS NOT NULL AND @RepeatCount < 2
        THROW 50008, ''RepeatCount must be 2 or greater because it includes the first display.'', 1;

    DECLARE @GroupId int = (SELECT GroupId FROM dbo.ToastGroup WHERE GroupName = @GroupName AND IsActive = 1);
    IF @GroupId IS NULL
        THROW 50009, ''Active toast group was not found.'', 1;

    DECLARE @CreatedUtc datetime2(7) = SYSUTCDATETIME();
    IF @PublishUtc IS NOT NULL AND @PublishUtc <= @CreatedUtc
        THROW 50013, ''PublishUtc must be in the future.'', 1;
    IF @ExpiresUtc IS NULL
    BEGIN
        BEGIN TRY
            SET @ExpiresUtc = CASE @DurationUnit
                WHEN ''Minutes'' THEN DATEADD(MINUTE, @ActiveDuration, COALESCE(@PublishUtc, @CreatedUtc))
                WHEN ''Hours'' THEN DATEADD(HOUR, @ActiveDuration, COALESCE(@PublishUtc, @CreatedUtc))
                WHEN ''Days'' THEN DATEADD(DAY, @ActiveDuration, COALESCE(@PublishUtc, @CreatedUtc))
            END;
        END TRY
        BEGIN CATCH
            IF ERROR_NUMBER() IN (517, 8115)
                THROW 50010, ''ActiveDuration exceeds the supported expiration date range.'', 1;
            THROW;
        END CATCH;
    END;
    IF @ExpiresUtc IS NULL OR @ExpiresUtc <= COALESCE(@PublishUtc, @CreatedUtc)
        THROW 50011, ''ExpiresUtc must be after publication.'', 1;

    INSERT dbo.ToastMessage (
        GroupId, Title, Subtitle, Body, AcknowledgeButtonText, CreatedUtc, PublishUtc,
        ExpiresUtc, RepeatIntervalSeconds, RepeatCount
    )
    VALUES (
        @GroupId, @Title, @Subtitle, @Body, @AcknowledgeButtonText, @CreatedUtc, @PublishUtc,
        @ExpiresUtc, @RepeatIntervalSeconds, @RepeatCount
    );
    SELECT CONVERT(bigint, SCOPE_IDENTITY()) AS MessageId;
END;
';

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
