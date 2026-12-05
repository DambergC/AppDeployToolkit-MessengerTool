-- Install in a disposable, non-system example database, not the MessengerTool database.
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRY
    BEGIN TRANSACTION;

    IF DB_NAME() IN (N'master', N'model', N'msdb', N'tempdb')
        THROW 50000, 'Select a non-system example database.', 1;
    IF OBJECT_ID(N'dbo.ExampleApiItem') IS NOT NULL
        OR OBJECT_ID(N'dbo.usp_ExampleApiRead') IS NOT NULL
        OR OBJECT_ID(N'dbo.usp_ExampleApiWrite') IS NOT NULL
        THROW 50001, 'Example objects already exist; nothing was changed.', 1;

    CREATE TABLE dbo.ExampleApiItem (
        Id int NOT NULL CONSTRAINT PK_ExampleApiItem PRIMARY KEY,
        ItemText nvarchar(200) NOT NULL
    );

    EXEC sys.sp_executesql N'
CREATE PROCEDURE dbo.usp_ExampleApiRead
    @Id int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT Id, ItemText FROM dbo.ExampleApiItem WHERE Id = @Id;
END;';

    EXEC sys.sp_executesql N'
CREATE PROCEDURE dbo.usp_ExampleApiWrite
    @Id int,
    @ItemText nvarchar(200)
AS
BEGIN
    SET NOCOUNT ON;
    IF @Id IS NULL OR @Id <= 0 OR @ItemText IS NULL OR LEN(LTRIM(RTRIM(@ItemText))) = 0
        THROW 50002, ''Id must be positive and ItemText must not be empty.'', 1;
    INSERT dbo.ExampleApiItem (Id, ItemText) VALUES (@Id, @ItemText);
    SELECT Id, ItemText FROM dbo.ExampleApiItem WHERE Id = @Id;
END;';

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
