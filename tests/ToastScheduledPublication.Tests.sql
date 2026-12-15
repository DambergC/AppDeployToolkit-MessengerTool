-- Run in a disposable database after installation or the scheduling upgrade.
SET QUOTED_IDENTIFIER ON;
SET NOCOUNT ON;
SET XACT_ABORT ON;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Name nvarchar(128) = N'Schedule-' + CONVERT(nvarchar(36), NEWID());
    INSERT dbo.ToastGroup (GroupName) VALUES (@Name);
    DECLARE @GroupId int = SCOPE_IDENTITY();
    INSERT dbo.ToastClient (ComputerName) VALUES (@Name);
    DECLARE @ClientId int = SCOPE_IDENTITY();
    INSERT dbo.ToastClientGroup (GroupId, ClientId) VALUES (@GroupId, @ClientId);

    DECLARE @Ids TABLE (MessageId bigint);
    DECLARE @PublishUtc datetime2(7) = DATEADD(HOUR, 1, SYSUTCDATETIME());
    INSERT @Ids EXEC dbo.usp_QueueToastMessage @GroupName = @Name, @Title = N'Scheduled',
        @Body = N'Body', @ActiveDuration = 2, @DurationUnit = 'Hours', @PublishUtc = @PublishUtc;
    DECLARE @ScheduledId bigint = (SELECT MessageId FROM @Ids);
    IF NOT EXISTS (SELECT 1 FROM dbo.ToastMessage WHERE MessageId = @ScheduledId
                   AND PublishUtc = @PublishUtc AND ExpiresUtc = DATEADD(HOUR, 2, @PublishUtc))
        THROW 51000, 'Duration must start at scheduled publication.', 1;

    DECLARE @Pending TABLE (MessageId bigint, Title nvarchar(200), Subtitle nvarchar(200), Body nvarchar(4000),
        AcknowledgeButtonText nvarchar(200), RepeatIntervalSeconds int, RepeatCount int, ExpiresUtc datetime2(7));
    INSERT @Pending EXEC dbo.usp_GetPendingToast @Name, @ScheduledId;
    IF EXISTS (SELECT 1 FROM @Pending)
        THROW 51001, 'Scheduled message was delivered before publication.', 1;

    UPDATE dbo.ToastMessage SET CreatedUtc = DATEADD(HOUR, -2, SYSUTCDATETIME()),
        PublishUtc = DATEADD(HOUR, -1, SYSUTCDATETIME()) WHERE MessageId = @ScheduledId;
    INSERT @Pending EXEC dbo.usp_GetPendingToast @Name, @ScheduledId;
    IF NOT EXISTS (SELECT 1 FROM @Pending WHERE MessageId = @ScheduledId)
        THROW 51002, 'Scheduled message was not delivered after publication.', 1;

    DELETE FROM @Ids;
    INSERT @Ids EXEC dbo.usp_QueueToastMessage @GroupName = @Name, @Title = N'Immediate',
        @Body = N'Body', @ActiveDuration = 2, @DurationUnit = 'Hours';
    DECLARE @ImmediateId bigint = (SELECT MessageId FROM @Ids);
    INSERT @Pending EXEC dbo.usp_GetPendingToast @Name, @ImmediateId;
    IF NOT EXISTS (SELECT 1 FROM @Pending WHERE MessageId = @ImmediateId)
        THROW 51003, 'Immediate message was not delivered.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.ToastMessage WHERE MessageId = @ImmediateId
                   AND PublishUtc IS NULL AND ExpiresUtc = DATEADD(HOUR, 2, CreatedUtc))
        THROW 51004, 'Immediate duration or publication changed.', 1;

    ROLLBACK TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;

DECLARE @ValidationGroup nvarchar(128) = N'Validate-' + CONVERT(nvarchar(36), NEWID());
INSERT dbo.ToastGroup (GroupName) VALUES (@ValidationGroup);
DECLARE @Future datetime2(7) = DATEADD(HOUR, 1, SYSUTCDATETIME());
DECLARE @Past datetime2(7) = DATEADD(HOUR, -1, SYSUTCDATETIME());
BEGIN TRY
    EXEC dbo.usp_QueueToastMessage @GroupName = @ValidationGroup, @Title = N'Invalid',
        @Body = N'Body', @ActiveDuration = 1, @DurationUnit = 'Hours', @PublishUtc = @Past;
    THROW 51005, 'A past publication time was accepted.', 1;
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() <> 50013 THROW;
END CATCH;
BEGIN TRY
    EXEC dbo.usp_QueueToastMessage @GroupName = @ValidationGroup, @Title = N'Invalid',
        @Body = N'Body', @ExpiresUtc = @Future, @PublishUtc = @Future;
    THROW 51006, 'Expiry at publication was accepted.', 1;
END TRY
BEGIN CATCH
    IF ERROR_NUMBER() <> 50011 THROW;
END CATCH;
IF EXISTS (SELECT 1 FROM dbo.ToastMessage AS m JOIN dbo.ToastGroup AS g ON g.GroupId = m.GroupId
           WHERE g.GroupName = @ValidationGroup)
    THROW 51007, 'Invalid schedule created a message.', 1;
DELETE FROM dbo.ToastGroup WHERE GroupName = @ValidationGroup;
PRINT 'Scheduled publication SQL tests passed.';
