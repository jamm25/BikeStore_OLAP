/*
BikeStoresDW - luoc do sao vat ly cho SSAS Multidimensional.
Chay trong SSMS sau khi da nap database BikeStores (01 va 02).

Giu khoa nguon de de doi chieu bai thuc hanh; day la mo hinh Type 1,
khong tao lich su SCD. Grain FactSales = (OrderID, ItemID), moi trang thai.
Script chi tao database/bang moi. Khong DROP, khong ghi de bang co san.
Database va tung bang duoc danh dau so huu de script ETL chi nap dung dich.
*/
USE [master];
GO
IF DB_ID(N'BikeStoresDW') IS NULL
BEGIN
    EXEC(N'CREATE DATABASE [BikeStoresDW];');
    EXEC(N'USE [BikeStoresDW];
        EXEC sys.sp_addextendedproperty
            @name=N''BikeStoresDW.ManagedBy'',
            @value=N''BikeStoresOLAP.StarSchema.v1'';');
END;
GO
USE [BikeStoresDW];
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF NOT EXISTS
(
    SELECT 1 FROM sys.extended_properties
    WHERE class = 0 AND name = N'BikeStoresDW.ManagedBy'
      AND CONVERT(nvarchar(128), value) = N'BikeStoresOLAP.StarSchema.v1'
)
    THROW 51000, 'BikeStoresDW already exists without this project ownership marker. No objects were changed. Use a separate database or inspect it manually.', 1;

DECLARE @Owner nvarchar(128) = N'BikeStoresOLAP.StarSchema.v1';
DECLARE @Tables TABLE (TableName sysname PRIMARY KEY);
INSERT @Tables VALUES
    (N'DimDate'), (N'DimProduct'), (N'DimStore'), (N'DimStaff'),
    (N'DimCustomer'), (N'DimOrderStatus'), (N'FactSales');

IF EXISTS
(
    SELECT 1 FROM @Tables AS e
    JOIN sys.objects AS o ON o.schema_id = SCHEMA_ID(N'dbo') AND o.name = e.TableName
    WHERE o.type <> 'U'
       OR NOT EXISTS
          (SELECT 1 FROM sys.extended_properties AS p
           WHERE p.class = 1 AND p.major_id = o.object_id AND p.minor_id = 0
             AND p.name = N'BikeStoresDW.ManagedBy'
             AND CONVERT(nvarchar(128), p.value) = @Owner)
)
    THROW 51001, 'A target object has a different type or ownership. No objects were changed.', 1;

-- Refuse an incompatible existing table instead of silently reusing it.
DECLARE @Columns TABLE
(
    TableName sysname, ColumnName sysname, TypeName sysname,
    MaxLength smallint, PrecisionValue tinyint, ScaleValue tinyint, IsNullable bit
);
INSERT @Columns VALUES
 (N'DimDate',N'DateKey',N'int',4,10,0,0),
 (N'DimDate',N'FullDate',N'date',3,10,0,0),
 (N'DimDate',N'CalendarYear',N'int',4,10,0,0),
 (N'DimDate',N'QuarterNumber',N'int',4,10,0,0),
 (N'DimDate',N'YearQuarterKey',N'int',4,10,0,0),
 (N'DimDate',N'YearQuarterLabel',N'varchar',7,0,0,0),
 (N'DimDate',N'MonthNumber',N'int',4,10,0,0),
 (N'DimDate',N'YearMonthKey',N'int',4,10,0,0),
 (N'DimDate',N'YearMonthLabel',N'varchar',7,0,0,0),
 (N'DimDate',N'DayOfMonth',N'int',4,10,0,0),
 (N'DimProduct',N'ProductKey',N'int',4,10,0,0),
 (N'DimProduct',N'ProductName',N'varchar',255,0,0,0),
 (N'DimProduct',N'BrandKey',N'int',4,10,0,0),
 (N'DimProduct',N'BrandName',N'varchar',255,0,0,0),
 (N'DimProduct',N'CategoryKey',N'int',4,10,0,0),
 (N'DimProduct',N'CategoryName',N'varchar',255,0,0,0),
 (N'DimProduct',N'ModelYear',N'smallint',2,5,0,0),
 (N'DimStore',N'StoreKey',N'int',4,10,0,0),
 (N'DimStore',N'StoreName',N'varchar',255,0,0,0),
 (N'DimStore',N'StoreCity',N'varchar',255,0,0,0),
 (N'DimStore',N'StoreState',N'varchar',10,0,0,0),
 (N'DimStore',N'StoreZipCode',N'varchar',7,0,0,0),
 (N'DimStore',N'StoreCityKey',N'varchar',266,0,0,0),
 (N'DimStaff',N'StaffKey',N'int',4,10,0,0),
 (N'DimStaff',N'StaffName',N'varchar',101,0,0,0),
 (N'DimStaff',N'IsActive',N'tinyint',1,3,0,0),
 (N'DimStaff',N'CurrentStoreKey',N'int',4,10,0,0),
 (N'DimStaff',N'ManagerKey',N'int',4,10,0,1),
 (N'DimCustomer',N'CustomerKey',N'int',4,10,0,0),
 (N'DimCustomer',N'CustomerName',N'varchar',511,0,0,0),
 (N'DimCustomer',N'CustomerCity',N'varchar',50,0,0,0),
 (N'DimCustomer',N'CustomerState',N'varchar',25,0,0,0),
 (N'DimCustomer',N'CustomerZipCode',N'varchar',7,0,0,0),
 (N'DimCustomer',N'CustomerCityKey',N'varchar',76,0,0,0),
 (N'DimOrderStatus',N'OrderStatusKey',N'tinyint',1,3,0,0),
 (N'DimOrderStatus',N'StatusName',N'varchar',10,0,0,0),
 (N'DimOrderStatus',N'StatusVietnamese',N'nvarchar',40,0,0,0),
 (N'FactSales',N'OrderID',N'int',4,10,0,0),
 (N'FactSales',N'ItemID',N'int',4,10,0,0),
 (N'FactSales',N'OrderDateKey',N'int',4,10,0,0),
 (N'FactSales',N'ProductKey',N'int',4,10,0,0),
 (N'FactSales',N'StoreKey',N'int',4,10,0,0),
 (N'FactSales',N'StaffKey',N'int',4,10,0,0),
 (N'FactSales',N'CustomerKey',N'int',4,10,0,0),
 (N'FactSales',N'OrderStatusKey',N'tinyint',1,3,0,0),
 (N'FactSales',N'Quantity',N'int',4,10,0,0),
 (N'FactSales',N'UnitPrice',N'decimal',9,19,4,0),
 (N'FactSales',N'DiscountRate',N'decimal',5,4,2,0),
 (N'FactSales',N'GrossAmount',N'decimal',9,19,4,0),
 (N'FactSales',N'DiscountAmount',N'decimal',9,19,4,0),
 (N'FactSales',N'NetAmount',N'decimal',9,19,4,0);

IF EXISTS
(
    SELECT 1 FROM @Columns AS e
    JOIN sys.tables AS t ON t.schema_id = SCHEMA_ID(N'dbo') AND t.name = e.TableName
    LEFT JOIN sys.columns AS c ON c.object_id = t.object_id AND c.name = e.ColumnName
    LEFT JOIN sys.types AS ty ON ty.user_type_id = c.user_type_id
    WHERE c.column_id IS NULL OR ty.name <> e.TypeName
       OR c.max_length <> e.MaxLength OR c.precision <> e.PrecisionValue
       OR c.scale <> e.ScaleValue OR c.is_nullable <> e.IsNullable
       OR c.is_identity = 1 OR c.is_computed = 1
)
OR EXISTS
(
    SELECT 1 FROM @Tables AS e
    JOIN sys.tables AS t ON t.schema_id = SCHEMA_ID(N'dbo') AND t.name = e.TableName
    WHERE (SELECT COUNT(*) FROM sys.columns WHERE object_id = t.object_id)
       <> (SELECT COUNT(*) FROM @Columns WHERE TableName = e.TableName)
)
    THROW 51002, 'A managed table has an incompatible column definition. No objects were changed.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @NewTables TABLE (TableName sysname PRIMARY KEY);
    INSERT @NewTables
    SELECT TableName FROM @Tables
    WHERE OBJECT_ID(N'dbo.' + TableName, N'U') IS NULL;

    IF OBJECT_ID(N'dbo.DimDate', N'U') IS NULL
        CREATE TABLE dbo.DimDate
        (
            DateKey int NOT NULL CONSTRAINT PK_DimDate PRIMARY KEY,
            FullDate date NOT NULL CONSTRAINT UQ_DimDate_FullDate UNIQUE,
            CalendarYear int NOT NULL,
            QuarterNumber int NOT NULL,
            YearQuarterKey int NOT NULL,
            YearQuarterLabel varchar(7) NOT NULL,
            MonthNumber int NOT NULL,
            YearMonthKey int NOT NULL,
            YearMonthLabel varchar(7) NOT NULL,
            DayOfMonth int NOT NULL
        );

    IF OBJECT_ID(N'dbo.DimProduct', N'U') IS NULL
        CREATE TABLE dbo.DimProduct
        (
            ProductKey int NOT NULL CONSTRAINT PK_DimProduct PRIMARY KEY,
            ProductName varchar(255) NOT NULL,
            BrandKey int NOT NULL,
            BrandName varchar(255) NOT NULL,
            CategoryKey int NOT NULL,
            CategoryName varchar(255) NOT NULL,
            ModelYear smallint NOT NULL
        );

    IF OBJECT_ID(N'dbo.DimStore', N'U') IS NULL
        CREATE TABLE dbo.DimStore
        (
            StoreKey int NOT NULL CONSTRAINT PK_DimStore PRIMARY KEY,
            StoreName varchar(255) NOT NULL,
            StoreCity varchar(255) NOT NULL,
            StoreState varchar(10) NOT NULL,
            StoreZipCode varchar(7) NOT NULL,
            StoreCityKey varchar(266) NOT NULL
        );

    IF OBJECT_ID(N'dbo.DimStaff', N'U') IS NULL
        CREATE TABLE dbo.DimStaff
        (
            StaffKey int NOT NULL CONSTRAINT PK_DimStaff PRIMARY KEY,
            StaffName varchar(101) NOT NULL,
            IsActive tinyint NOT NULL,
            CurrentStoreKey int NOT NULL,
            ManagerKey int NULL
        );

    IF OBJECT_ID(N'dbo.DimCustomer', N'U') IS NULL
        CREATE TABLE dbo.DimCustomer
        (
            CustomerKey int NOT NULL CONSTRAINT PK_DimCustomer PRIMARY KEY,
            CustomerName varchar(511) NOT NULL,
            CustomerCity varchar(50) NOT NULL,
            CustomerState varchar(25) NOT NULL,
            CustomerZipCode varchar(7) NOT NULL,
            CustomerCityKey varchar(76) NOT NULL
        );

    IF OBJECT_ID(N'dbo.DimOrderStatus', N'U') IS NULL
        CREATE TABLE dbo.DimOrderStatus
        (
            OrderStatusKey tinyint NOT NULL CONSTRAINT PK_DimOrderStatus PRIMARY KEY,
            StatusName varchar(10) NOT NULL,
            StatusVietnamese nvarchar(20) NOT NULL
        );

    IF OBJECT_ID(N'dbo.FactSales', N'U') IS NULL
        CREATE TABLE dbo.FactSales
        (
            OrderID int NOT NULL,
            ItemID int NOT NULL,
            OrderDateKey int NOT NULL,
            ProductKey int NOT NULL,
            StoreKey int NOT NULL,
            StaffKey int NOT NULL,
            CustomerKey int NOT NULL,
            OrderStatusKey tinyint NOT NULL,
            Quantity int NOT NULL,
            UnitPrice decimal(19,4) NOT NULL,
            DiscountRate decimal(4,2) NOT NULL,
            GrossAmount decimal(19,4) NOT NULL,
            DiscountAmount decimal(19,4) NOT NULL,
            NetAmount decimal(19,4) NOT NULL,
            CONSTRAINT PK_FactSales PRIMARY KEY (OrderID, ItemID),
            CONSTRAINT FK_FactSales_DimDate FOREIGN KEY (OrderDateKey) REFERENCES dbo.DimDate(DateKey),
            CONSTRAINT FK_FactSales_DimProduct FOREIGN KEY (ProductKey) REFERENCES dbo.DimProduct(ProductKey),
            CONSTRAINT FK_FactSales_DimStore FOREIGN KEY (StoreKey) REFERENCES dbo.DimStore(StoreKey),
            CONSTRAINT FK_FactSales_DimStaff FOREIGN KEY (StaffKey) REFERENCES dbo.DimStaff(StaffKey),
            CONSTRAINT FK_FactSales_DimCustomer FOREIGN KEY (CustomerKey) REFERENCES dbo.DimCustomer(CustomerKey),
            CONSTRAINT FK_FactSales_DimOrderStatus FOREIGN KEY (OrderStatusKey) REFERENCES dbo.DimOrderStatus(OrderStatusKey),
            CONSTRAINT CK_FactSales_Quantity CHECK (Quantity > 0),
            CONSTRAINT CK_FactSales_UnitPrice CHECK (UnitPrice >= 0),
            CONSTRAINT CK_FactSales_DiscountRate CHECK (DiscountRate BETWEEN 0 AND 1),
            CONSTRAINT CK_FactSales_Amounts CHECK
                (GrossAmount >= 0 AND DiscountAmount >= 0 AND NetAmount >= 0
                 AND GrossAmount = DiscountAmount + NetAmount)
        );

    DECLARE @TableName sysname;
    DECLARE MarkNewTables CURSOR LOCAL FAST_FORWARD FOR SELECT TableName FROM @NewTables;
    OPEN MarkNewTables;
    FETCH NEXT FROM MarkNewTables INTO @TableName;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC sys.sp_addextendedproperty @name=N'BikeStoresDW.ManagedBy', @value=@Owner,
            @level0type=N'SCHEMA', @level0name=N'dbo',
            @level1type=N'TABLE', @level1name=@TableName;
        FETCH NEXT FROM MarkNewTables INTO @TableName;
    END;
    CLOSE MarkNewTables;
    DEALLOCATE MarkNewTables;

    -- Re-check existing key definitions; do not repair or replace user changes.
    IF EXISTS
    (
        SELECT 1 FROM @Tables AS e
        WHERE NOT EXISTS
        (
            SELECT 1 FROM sys.indexes AS i
            WHERE i.object_id = OBJECT_ID(N'dbo.' + e.TableName)
              AND i.is_primary_key = 1 AND i.is_disabled = 0
              AND (SELECT COUNT(*) FROM sys.index_columns AS ic
                   WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal > 0)
                  = CASE WHEN e.TableName = N'FactSales' THEN 2 ELSE 1 END
              AND EXISTS
                  (SELECT 1 FROM sys.index_columns AS ic
                   JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
                   WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal = 1
                     AND c.name = CASE e.TableName WHEN N'DimDate' THEN N'DateKey'
                          WHEN N'DimProduct' THEN N'ProductKey' WHEN N'DimStore' THEN N'StoreKey'
                          WHEN N'DimStaff' THEN N'StaffKey' WHEN N'DimCustomer' THEN N'CustomerKey'
                          WHEN N'DimOrderStatus' THEN N'OrderStatusKey' ELSE N'OrderID' END)
              AND (e.TableName <> N'FactSales' OR EXISTS
                  (SELECT 1 FROM sys.index_columns AS ic
                   JOIN sys.columns AS c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
                   WHERE ic.object_id = i.object_id AND ic.index_id = i.index_id
                     AND ic.key_ordinal = 2 AND c.name = N'ItemID'))
        )
    )
        THROW 51003, 'A managed table has an incompatible primary key. The schema transaction was rolled back.', 1;

    DECLARE @ForeignKeys TABLE (ChildColumn sysname, ParentTable sysname, ParentColumn sysname);
    INSERT @ForeignKeys VALUES
        (N'OrderDateKey',N'DimDate',N'DateKey'), (N'ProductKey',N'DimProduct',N'ProductKey'),
        (N'StoreKey',N'DimStore',N'StoreKey'), (N'StaffKey',N'DimStaff',N'StaffKey'),
        (N'CustomerKey',N'DimCustomer',N'CustomerKey'), (N'OrderStatusKey',N'DimOrderStatus',N'OrderStatusKey');
    IF EXISTS
    (
        SELECT 1 FROM @ForeignKeys AS e
        WHERE NOT EXISTS
        (
            SELECT 1 FROM sys.foreign_keys AS fk
            JOIN sys.foreign_key_columns AS fkc ON fkc.constraint_object_id = fk.object_id
            JOIN sys.columns AS c ON c.object_id = fkc.parent_object_id AND c.column_id = fkc.parent_column_id
            JOIN sys.columns AS p ON p.object_id = fkc.referenced_object_id AND p.column_id = fkc.referenced_column_id
            WHERE fk.parent_object_id = OBJECT_ID(N'dbo.FactSales')
              AND fk.referenced_object_id = OBJECT_ID(N'dbo.' + e.ParentTable)
              AND c.name = e.ChildColumn AND p.name = e.ParentColumn
              AND fk.is_disabled = 0 AND fk.is_not_trusted = 0
              AND (SELECT COUNT(*) FROM sys.foreign_key_columns WHERE constraint_object_id = fk.object_id) = 1
        )
    )
        THROW 51004, 'A managed table has an incompatible or disabled foreign key. The schema transaction was rolled back.', 1;

    COMMIT TRANSACTION;
    PRINT 'BikeStoresDW: six physical dimension tables and FactSales are ready. Run 06_load_star_schema.sql next.';
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
