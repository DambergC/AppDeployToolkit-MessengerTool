-- Run after Install-ToastDatabase.sql in a disposable database, before or after
-- Enable-ToastGuiAdministration.sql. All test data is rolled back.
SET NOCOUNT ON;
SET XACT_ABORT ON;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @GroupName nvarchar(128) = N'ImportTest-' + CONVERT(nvarchar(36), NEWID());
    DECLARE @ComputerName nvarchar(256) = N'PC&' + CONVERT(nvarchar(36), NEWID());
    DECLARE @Computers xml = (
        SELECT v.ComputerName AS [@name]
        FROM (VALUES (@ComputerName), (@ComputerName)) AS v(ComputerName)
        FOR XML PATH('computer'), ROOT('computers'), TYPE
    );
    DECLARE @Result TABLE (ComputerCount int);
    CREATE USER ToastComputerImportTest WITHOUT LOGIN;
    ALTER ROLE ToastMessageAdmin ADD MEMBER ToastComputerImportTest;
    EXECUTE AS USER = 'ToastComputerImportTest';
    INSERT @Result EXEC dbo.usp_ImportToastComputers @GroupName, @Computers;
    INSERT @Result EXEC dbo.usp_ImportToastComputers @GroupName, @Computers;
    REVERT;
    IF (SELECT COUNT(*) FROM @Result WHERE ComputerCount = 1) <> 2
        THROW 51000, 'Computer import did not deduplicate names.', 1;
    IF (SELECT COUNT(*) FROM dbo.ToastClient AS c
        JOIN dbo.ToastClientGroup AS cg ON cg.ClientId = c.ClientId
        JOIN dbo.ToastGroup AS g ON g.GroupId = cg.GroupId
        WHERE c.ComputerName = @ComputerName AND g.GroupName = @GroupName) <> 1
        THROW 51001, 'Computer import did not preserve a single membership.', 1;
    ROLLBACK TRANSACTION;
    PRINT 'Computer import SQL tests passed.';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
