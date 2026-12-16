-- Run as a DBA in an existing application database.
SET XACT_ABORT ON;
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'dbo.ToastGroup', N'U') IS NULL OR OBJECT_ID(N'dbo.ToastClientGroup', N'U') IS NULL
        OR DATABASE_PRINCIPAL_ID(N'ToastMessageAdmin') IS NULL
        THROW 50001, 'Select an installed Toast application database.', 1;
    IF OBJECT_ID(N'dbo.usp_DeleteToastGroup', N'P') IS NULL
        EXEC(N'CREATE PROCEDURE dbo.usp_DeleteToastGroup AS RETURN 0;');
    EXEC(N'
ALTER PROCEDURE dbo.usp_DeleteToastGroup @GroupId int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRY
        BEGIN TRANSACTION;
        IF NOT EXISTS (SELECT 1 FROM dbo.ToastGroup WITH (UPDLOCK, HOLDLOCK) WHERE GroupId = @GroupId)
            THROW 50005, ''Group not found.'', 1;
        DELETE FROM dbo.ToastClientGroup WHERE GroupId = @GroupId;
        DELETE FROM dbo.ToastGroup WHERE GroupId = @GroupId;
        COMMIT TRANSACTION;
        SELECT @GroupId AS GroupId;
    END TRY
    BEGIN CATCH
        DECLARE @ErrorNumber int = ERROR_NUMBER();
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        IF @ErrorNumber = 547
            THROW 50006, ''Group is referenced by messages or other records and cannot be deleted.'', 1;
        THROW;
    END CATCH;
END;');
    GRANT EXECUTE ON OBJECT::dbo.usp_DeleteToastGroup TO ToastMessageAdmin;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
