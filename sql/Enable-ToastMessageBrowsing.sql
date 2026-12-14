-- Run as a DBA in the existing application database.
-- The GUI reads queued messages but does not modify them.
IF OBJECT_ID(N'dbo.ToastMessage', N'U') IS NULL OR DATABASE_PRINCIPAL_ID(N'ToastMessageAdmin') IS NULL
    THROW 50001, 'ToastMessage and the ToastMessageAdmin role must exist in the selected database.', 1;
GRANT SELECT ON OBJECT::dbo.ToastMessage TO ToastMessageAdmin;
