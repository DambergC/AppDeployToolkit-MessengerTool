-- Run in a disposable database after installation or Enable-ToastGroupDeletion.sql.
SET NOCOUNT ON;
DECLARE @Name nvarchar(128) = N'DeleteTest-' + CONVERT(nvarchar(36), NEWID());
DECLARE @ComputerName nvarchar(256) = N'PC-' + CONVERT(nvarchar(36), NEWID());
DECLARE @GroupId int, @ClientId int, @MessageId bigint;
BEGIN TRY
    INSERT dbo.ToastGroup (GroupName) VALUES (@Name);
    SET @GroupId = SCOPE_IDENTITY();
    INSERT dbo.ToastClient (ComputerName) VALUES (@ComputerName);
    SET @ClientId = SCOPE_IDENTITY();
    INSERT dbo.ToastClientGroup (ClientId, GroupId) VALUES (@ClientId, @GroupId);
    INSERT dbo.ToastMessage (GroupId, Title, Body, ExpiresUtc)
        VALUES (@GroupId, N'Test', N'Test', DATEADD(day, 1, SYSUTCDATETIME()));
    SET @MessageId = SCOPE_IDENTITY();

    DECLARE @Blocked bit = 0;
    BEGIN TRY
        EXEC dbo.usp_DeleteToastGroup @GroupId;
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() <> 50006 THROW;
        SET @Blocked = 1;
    END CATCH;
    IF @Blocked = 0 OR NOT EXISTS (SELECT 1 FROM dbo.ToastClientGroup WHERE GroupId = @GroupId AND ClientId = @ClientId)
        THROW 51000, 'Deletion must be blocked and membership preserved when a message references the group.', 1;

    DELETE dbo.ToastMessage WHERE MessageId = @MessageId;
    DECLARE @Result TABLE (GroupId int);
    INSERT @Result EXEC dbo.usp_DeleteToastGroup @GroupId;
    IF NOT EXISTS (SELECT 1 FROM @Result WHERE GroupId = @GroupId)
        OR EXISTS (SELECT 1 FROM dbo.ToastGroup WHERE GroupId = @GroupId)
        OR EXISTS (SELECT 1 FROM dbo.ToastClientGroup WHERE GroupId = @GroupId)
        OR NOT EXISTS (SELECT 1 FROM dbo.ToastClient WHERE ClientId = @ClientId)
        THROW 51001, 'Deletion did not remove the group and memberships while preserving the computer.', 1;
    DELETE dbo.ToastClient WHERE ClientId = @ClientId;
    PRINT 'Group deletion SQL tests passed.';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    DELETE dbo.ToastMessage WHERE MessageId = @MessageId;
    DELETE dbo.ToastClientGroup WHERE GroupId = @GroupId;
    DELETE dbo.ToastGroup WHERE GroupId = @GroupId;
    DELETE dbo.ToastClient WHERE ClientId = @ClientId;
    THROW;
END CATCH;
