-- Run after Install-ToastDatabase.sql and Enable-ToastGuiAdministration.sql
-- in a disposable database. All test data is rolled back.
SET QUOTED_IDENTIFIER ON;
SET NOCOUNT ON;
SET XACT_ABORT ON;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @GroupName nvarchar(128) = N'GuiTest-' + CONVERT(nvarchar(36), NEWID());
    DECLARE @Sid nvarchar(184) = N'S-1-5-21-' + CONVERT(nvarchar(36), NEWID());
    DECLARE @OtherSid nvarchar(184) = N'S-1-5-21-' + CONVERT(nvarchar(36), NEWID());
    INSERT dbo.ToastGroup (GroupName) VALUES (@GroupName);
    DECLARE @GroupId int = SCOPE_IDENTITY();
    INSERT dbo.ToastClient (ComputerName) VALUES (@GroupName);
    DECLARE @ClientId int = SCOPE_IDENTITY();
    INSERT dbo.ToastClientGroup (ClientId, GroupId) VALUES (@ClientId, @GroupId);
    DECLARE @Users xml = (
        SELECT u.sid AS [@sid], u.account AS [@account], u.dn AS [@dn]
        FROM (VALUES (@Sid, N'first', N'CN=First,DC=test'),
                     (@OtherSid, N'other', N'CN=Other,DC=test')) AS u(sid, account, dn)
        FOR XML PATH('user'), ROOT('users'), TYPE
    );
    CREATE USER ToastGuiSqlTest WITHOUT LOGIN;
    ALTER ROLE ToastMessageAdmin ADD MEMBER ToastGuiSqlTest;
    EXECUTE AS USER = 'ToastGuiSqlTest';
    EXEC dbo.usp_ImportToastUsers @GroupName, @Users;
    SET @Users = (
        SELECT @Sid AS [@sid], N'updated' AS [@account], N'CN=Updated,DC=test' AS [@dn]
        FOR XML PATH('user'), ROOT('users'), TYPE
    );
    EXEC dbo.usp_ImportToastUsers @GroupName, @Users;
    IF HAS_PERMS_BY_NAME('dbo.ToastMessage', 'OBJECT', 'DELETE') = 1
        THROW 51005, 'The administrator role was granted direct message deletion.', 1;
    REVERT;
    IF (SELECT COUNT(*) FROM dbo.ToastUserGroup WHERE GroupId = @GroupId AND UserSid = @Sid) <> 1
        THROW 51000, 'User import did not preserve a single membership.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.ToastUserGroup WHERE GroupId = @GroupId AND UserSid = @OtherSid)
        OR NOT EXISTS (SELECT 1 FROM dbo.ToastClientGroup WHERE GroupId = @GroupId AND ClientId = @ClientId)
        THROW 51006, 'An existing user or computer membership was removed.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.ToastUser WHERE UserSid = @Sid AND AccountName = N'updated' AND DistinguishedName = N'CN=Updated,DC=test')
        THROW 51001, 'User details were not updated.', 1;

    DECLARE @ComputerName nvarchar(256) = N'PC&' + CONVERT(nvarchar(36), NEWID());
    DECLARE @Computers xml = (
        SELECT v.ComputerName AS [@name]
        FROM (VALUES (@ComputerName), (@ComputerName)) AS v(ComputerName)
        FOR XML PATH('computer'), ROOT('computers'), TYPE
    );
    DECLARE @ImportResult TABLE (ComputerCount int);
    EXECUTE AS USER = 'ToastGuiSqlTest';
    INSERT @ImportResult EXEC dbo.usp_ImportToastComputers @GroupName, @Computers;
    EXEC dbo.usp_ImportToastComputers @GroupName, @Computers;
    REVERT;
    IF NOT EXISTS (SELECT 1 FROM @ImportResult WHERE ComputerCount = 1)
        THROW 51007, 'Computer import did not deduplicate names.', 1;
    IF (SELECT COUNT(*) FROM dbo.ToastClient AS c
        JOIN dbo.ToastClientGroup AS cg ON cg.ClientId = c.ClientId
        WHERE c.ComputerName = @ComputerName AND cg.GroupId = @GroupId) <> 1
        OR NOT EXISTS (SELECT 1 FROM dbo.ToastClientGroup WHERE GroupId = @GroupId AND ClientId = @ClientId)
        OR NOT EXISTS (SELECT 1 FROM dbo.ToastUserGroup WHERE GroupId = @GroupId AND UserSid = @Sid)
        THROW 51008, 'Computer import did not preserve additive memberships.', 1;

    UPDATE dbo.ToastClient SET IsActive = 0 WHERE ClientId = @ClientId;
    DECLARE @GroupComputers TABLE (ComputerName nvarchar(256), IsActive bit);
    EXECUTE AS USER = 'ToastGuiSqlTest';
    INSERT @GroupComputers
    SELECT c.ComputerName, c.IsActive
    FROM dbo.ToastClient AS c
    INNER JOIN dbo.ToastClientGroup AS cg ON cg.ClientId = c.ClientId
    INNER JOIN dbo.ToastGroup AS g ON g.GroupId = cg.GroupId
    WHERE g.GroupName = @GroupName;
    DECLARE @TemplateResult TABLE (TemplateId int);
    INSERT dbo.ToastMessageTemplate (Name, Title, Subtitle, Body, AcknowledgeButtonText)
    OUTPUT inserted.TemplateId INTO @TemplateResult
    VALUES (N'GUI template', N'Template title', N'Subtitle', N'Saved content', N'OK');
    IF NOT EXISTS (SELECT 1 FROM dbo.ToastMessageTemplate
                   WHERE TemplateId = (SELECT TemplateId FROM @TemplateResult)
                     AND Title = N'Template title' AND Body = N'Saved content')
        THROW 51010, 'The administrator cannot save and read a message template.', 1;
    REVERT;
    IF (SELECT COUNT(*) FROM @GroupComputers) <> 2
        OR NOT EXISTS (SELECT 1 FROM @GroupComputers WHERE ComputerName = @GroupName AND IsActive = 0)
        OR NOT EXISTS (SELECT 1 FROM @GroupComputers WHERE ComputerName = @ComputerName AND IsActive = 1)
        THROW 51011, 'Group lookup did not include all active and inactive computers.', 1;

    INSERT dbo.ToastMessage (GroupId, Title, Body, ExpiresUtc)
    VALUES (@GroupId, N'Delete test', N'Test', DATEADD(HOUR, 1, SYSUTCDATETIME()));
    DECLARE @MessageId bigint = SCOPE_IDENTITY();
    DECLARE @Pending TABLE (MessageId bigint, Title nvarchar(200), Subtitle nvarchar(200), Body nvarchar(max),
        AcknowledgeButtonText nvarchar(200), RepeatIntervalSeconds int, RepeatCount int, ExpiresUtc datetime2(7));
    INSERT @Pending EXEC dbo.usp_GetPendingToast @ComputerName, @MessageId;
    IF NOT EXISTS (SELECT 1 FROM @Pending WHERE MessageId = @MessageId)
        THROW 51009, 'Imported computer cannot receive its group message.', 1;
    DECLARE @Result TABLE (Deleted int);
    EXECUTE AS USER = 'ToastGuiSqlTest';
    EXEC sys.sp_set_session_context @key = N'DomainUser', @value = N'TEST\Administrator';
    INSERT @Result EXEC dbo.usp_DeleteToastMessage @MessageId;
    EXEC sys.sp_set_session_context @key = N'DomainUser', @value = NULL;
    REVERT;
    IF NOT EXISTS (SELECT 1 FROM @Result WHERE Deleted = 1) OR EXISTS (SELECT 1 FROM dbo.ToastMessage WHERE MessageId = @MessageId)
        THROW 51002, 'Message deletion failed.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.ToastMessageAudit WHERE MessageId = @MessageId AND EventType = 'DELETE' AND DomainUser = N'TEST\Administrator')
        THROW 51003, 'Message deletion was not audited.', 1;
    DELETE FROM @Result;
    INSERT @Result EXEC dbo.usp_DeleteToastMessage @MessageId;
    IF NOT EXISTS (SELECT 1 FROM @Result WHERE Deleted = 0)
        THROW 51004, 'Deleting a missing message did not report zero rows.', 1;
    ROLLBACK TRANSACTION;
    PRINT 'GUI administration SQL tests passed.';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
