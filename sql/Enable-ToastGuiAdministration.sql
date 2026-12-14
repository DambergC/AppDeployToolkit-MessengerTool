-- Run as a DBA in an existing application database. GUI computer imports are additive.
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
SET XACT_ABORT ON;
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'dbo.ToastGroup', N'U') IS NULL OR OBJECT_ID(N'dbo.ToastMessage', N'U') IS NULL
        OR OBJECT_ID(N'dbo.ToastClient', N'U') IS NULL OR OBJECT_ID(N'dbo.ToastClientGroup', N'U') IS NULL
        OR DATABASE_PRINCIPAL_ID(N'ToastMessageAdmin') IS NULL
        THROW 50001, 'Select an installed Toast application database.', 1;

    IF OBJECT_ID(N'dbo.ToastUser', N'U') IS NULL
        CREATE TABLE dbo.ToastUser (
            UserSid nvarchar(184) NOT NULL CONSTRAINT PK_ToastUser PRIMARY KEY,
            AccountName nvarchar(256) NOT NULL,
            DistinguishedName nvarchar(2048) NOT NULL
        );
    IF OBJECT_ID(N'dbo.ToastUserGroup', N'U') IS NULL
        CREATE TABLE dbo.ToastUserGroup (
            UserSid nvarchar(184) NOT NULL,
            GroupId int NOT NULL,
            CONSTRAINT PK_ToastUserGroup PRIMARY KEY (UserSid, GroupId),
            CONSTRAINT FK_ToastUserGroup_User FOREIGN KEY (UserSid) REFERENCES dbo.ToastUser(UserSid),
            CONSTRAINT FK_ToastUserGroup_Group FOREIGN KEY (GroupId) REFERENCES dbo.ToastGroup(GroupId)
        );

    IF OBJECT_ID(N'dbo.usp_ImportToastUsers', N'P') IS NULL
        EXEC(N'CREATE PROCEDURE dbo.usp_ImportToastUsers AS RETURN 0;');
    EXEC(N'
ALTER PROCEDURE dbo.usp_ImportToastUsers @GroupName nvarchar(128), @Users xml
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @GroupName = NULLIF(LTRIM(RTRIM(@GroupName)), N'''');
    IF @GroupName IS NULL OR @Users IS NULL
        THROW 50002, ''A group name and user list are required.'', 1;

    DECLARE @Raw TABLE (UserSid nvarchar(max), AccountName nvarchar(max), DistinguishedName nvarchar(max));
    INSERT @Raw (UserSid, AccountName, DistinguishedName)
    SELECT n.value(''string((@sid)[1])'', ''nvarchar(max)''), n.value(''string((@account)[1])'', ''nvarchar(max)''),
           n.value(''string((@dn)[1])'', ''nvarchar(max)'')
    FROM @Users.nodes(''/users/user'') AS members(n);
    IF EXISTS (SELECT 1 FROM @Raw WHERE NULLIF(LTRIM(RTRIM(UserSid)), N'''') IS NULL OR DATALENGTH(UserSid) > 368
               OR NULLIF(LTRIM(RTRIM(AccountName)), N'''') IS NULL OR DATALENGTH(AccountName) > 512
               OR NULLIF(LTRIM(RTRIM(DistinguishedName)), N'''') IS NULL OR DATALENGTH(DistinguishedName) > 4096)
        THROW 50003, ''The user list contains an invalid user.'', 1;
    DECLARE @Members TABLE (UserSid nvarchar(184) PRIMARY KEY, AccountName nvarchar(256), DistinguishedName nvarchar(2048));
    INSERT @Members (UserSid, AccountName, DistinguishedName)
    SELECT UserSid, AccountName, DistinguishedName FROM @Raw;
    IF NOT EXISTS (SELECT 1 FROM @Members)
        THROW 50004, ''The user list is empty.'', 1;

    BEGIN TRY
        BEGIN TRANSACTION;
        IF NOT EXISTS (SELECT 1 FROM dbo.ToastGroup WITH (UPDLOCK, HOLDLOCK) WHERE GroupName = @GroupName)
            INSERT dbo.ToastGroup (GroupName) VALUES (@GroupName);
        DECLARE @GroupId int = (SELECT GroupId FROM dbo.ToastGroup WHERE GroupName = @GroupName);
        UPDATE u SET AccountName = m.AccountName, DistinguishedName = m.DistinguishedName
        FROM dbo.ToastUser AS u INNER JOIN @Members AS m ON m.UserSid = u.UserSid;
        INSERT dbo.ToastUser (UserSid, AccountName, DistinguishedName)
        SELECT m.UserSid, m.AccountName, m.DistinguishedName FROM @Members AS m
        WHERE NOT EXISTS (SELECT 1 FROM dbo.ToastUser AS u WITH (UPDLOCK, HOLDLOCK) WHERE u.UserSid = m.UserSid);
        INSERT dbo.ToastUserGroup (UserSid, GroupId)
        SELECT m.UserSid, @GroupId FROM @Members AS m
        WHERE NOT EXISTS (SELECT 1 FROM dbo.ToastUserGroup AS ug WITH (UPDLOCK, HOLDLOCK)
                          WHERE ug.UserSid = m.UserSid AND ug.GroupId = @GroupId);
        COMMIT TRANSACTION;
        SELECT COUNT(*) AS UserCount FROM @Members;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;');

    IF OBJECT_ID(N'dbo.usp_ImportToastComputers', N'P') IS NULL
        EXEC(N'CREATE PROCEDURE dbo.usp_ImportToastComputers AS RETURN 0;');
    EXEC(N'
ALTER PROCEDURE dbo.usp_ImportToastComputers @GroupName nvarchar(128), @Computers xml
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @GroupName = NULLIF(LTRIM(RTRIM(@GroupName)), N'''');
    IF @GroupName IS NULL OR @Computers IS NULL
        THROW 50002, ''A group name and computer list are required.'', 1;

    DECLARE @Raw TABLE (ComputerName nvarchar(max));
    INSERT @Raw (ComputerName)
    SELECT n.value(''string((@name)[1])'', ''nvarchar(max)'')
    FROM @Computers.nodes(''/computers/computer'') AS members(n);
    IF EXISTS (SELECT 1 FROM @Raw WHERE NULLIF(LTRIM(RTRIM(ComputerName)), N'''') IS NULL
               OR DATALENGTH(ComputerName) > 512)
        THROW 50003, ''The computer list contains an invalid name.'', 1;
    DECLARE @Members TABLE (ComputerName nvarchar(256) PRIMARY KEY);
    INSERT @Members (ComputerName) SELECT DISTINCT ComputerName FROM @Raw;
    IF NOT EXISTS (SELECT 1 FROM @Members)
        THROW 50004, ''The computer list is empty.'', 1;

    BEGIN TRY
        BEGIN TRANSACTION;
        IF NOT EXISTS (SELECT 1 FROM dbo.ToastGroup WITH (UPDLOCK, HOLDLOCK) WHERE GroupName = @GroupName)
            INSERT dbo.ToastGroup (GroupName) VALUES (@GroupName);
        DECLARE @GroupId int = (SELECT GroupId FROM dbo.ToastGroup WHERE GroupName = @GroupName);
        INSERT dbo.ToastClient (ComputerName)
        SELECT m.ComputerName FROM @Members AS m
        WHERE NOT EXISTS (SELECT 1 FROM dbo.ToastClient AS c WITH (UPDLOCK, HOLDLOCK)
                          WHERE c.ComputerName = m.ComputerName);
        INSERT dbo.ToastClientGroup (ClientId, GroupId)
        SELECT c.ClientId, @GroupId FROM @Members AS m
        INNER JOIN dbo.ToastClient AS c ON c.ComputerName = m.ComputerName
        WHERE NOT EXISTS (SELECT 1 FROM dbo.ToastClientGroup AS cg WITH (UPDLOCK, HOLDLOCK)
                          WHERE cg.ClientId = c.ClientId AND cg.GroupId = @GroupId);
        COMMIT TRANSACTION;
        SELECT COUNT(*) AS ComputerCount FROM @Members;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;');

    IF OBJECT_ID(N'dbo.usp_DeleteToastMessage', N'P') IS NULL
        EXEC(N'CREATE PROCEDURE dbo.usp_DeleteToastMessage AS RETURN 0;');
    EXEC(N'
ALTER PROCEDURE dbo.usp_DeleteToastMessage @MessageId bigint
AS
BEGIN
    SET NOCOUNT ON;
    DELETE FROM dbo.ToastMessage WHERE MessageId = @MessageId;
    SELECT @@ROWCOUNT AS Deleted;
END;');
    GRANT EXECUTE ON OBJECT::dbo.usp_ImportToastUsers TO ToastMessageAdmin;
    GRANT EXECUTE ON OBJECT::dbo.usp_ImportToastComputers TO ToastMessageAdmin;
    GRANT EXECUTE ON OBJECT::dbo.usp_DeleteToastMessage TO ToastMessageAdmin;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
