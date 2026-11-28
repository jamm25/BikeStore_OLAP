/*
Kiem tra kho BikeStoresDW sau ETL, truoc khi Deploy/Process SSAS.
Chi doc nguon va kho; tao bang tam trong session de doi soat tung dong.
Chay lai script 05 de kiem tra dinh nghia cot/khoa neu da sua cau truc bang.
*/
USE [BikeStoresDW];
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'BikeStoresDW' OR DB_ID(N'BikeStores') IS NULL
    THROW 51200, 'Validation requires BikeStoresDW and source database BikeStores.', 1;

DECLARE @Tables TABLE (TableName sysname PRIMARY KEY, ExpectedRows int NULL);
INSERT @Tables VALUES
    (N'DimDate', NULL), (N'DimProduct', 321), (N'DimStore', 3),
    (N'DimStaff', 10), (N'DimCustomer', 1446), (N'DimOrderStatus', 4), (N'FactSales', 4722);
IF NOT EXISTS
   (SELECT 1 FROM sys.extended_properties
    WHERE class = 0 AND name = N'BikeStoresDW.ManagedBy'
      AND CONVERT(nvarchar(128), value) = N'BikeStoresOLAP.StarSchema.v1')
   OR EXISTS
   (SELECT 1 FROM @Tables AS e
    WHERE NOT EXISTS
       (SELECT 1 FROM sys.tables AS t
        JOIN sys.extended_properties AS p ON p.class = 1 AND p.major_id = t.object_id AND p.minor_id = 0
        WHERE t.schema_id = SCHEMA_ID(N'dbo') AND t.name = e.TableName
          AND p.name = N'BikeStoresDW.ManagedBy'
          AND CONVERT(nvarchar(128), p.value) = N'BikeStoresOLAP.StarSchema.v1'))
    THROW 51201, 'Ownership or target-table check failed. Run and inspect script 05.', 1;

-- All six star relationships must exist and be trusted/enabled.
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
    THROW 51202, 'A star-schema foreign key is missing, disabled, untrusted, or incompatible.', 1;

BEGIN TRY
    SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
    BEGIN TRANSACTION;

    IF (SELECT COUNT_BIG(*) FROM BikeStores.production.brands) <> 9
       OR (SELECT COUNT_BIG(*) FROM BikeStores.production.categories) <> 7
       OR (SELECT COUNT_BIG(*) FROM BikeStores.production.products) <> 321
       OR (SELECT COUNT_BIG(*) FROM BikeStores.sales.customers) <> 1445
       OR (SELECT COUNT_BIG(*) FROM BikeStores.sales.stores) <> 3
       OR (SELECT COUNT_BIG(*) FROM BikeStores.sales.staffs) <> 10
       OR (SELECT COUNT_BIG(*) FROM BikeStores.sales.orders) <> 1615
       OR (SELECT COUNT_BIG(*) FROM BikeStores.sales.order_items) <> 4722
        THROW 51211, 'Source row counts differ from the supplied BikeStores sample.', 1;

    IF (SELECT COUNT_BIG(*) FROM dbo.DimProduct) <> 321
       OR (SELECT COUNT_BIG(*) FROM dbo.DimStore) <> 3
       OR (SELECT COUNT_BIG(*) FROM dbo.DimStaff) <> 10
       OR (SELECT COUNT_BIG(*) FROM dbo.DimCustomer) <> 1446
       OR (SELECT COUNT_BIG(*) FROM dbo.DimOrderStatus) <> 4
       OR (SELECT COUNT_BIG(*) FROM dbo.FactSales) <> 4722
        THROW 51203, 'Warehouse row counts differ from the supplied BikeStores sample.', 1;

    IF EXISTS (SELECT OrderID, ItemID FROM dbo.FactSales GROUP BY OrderID, ItemID HAVING COUNT_BIG(*) > 1)
       OR EXISTS
       (SELECT 1 FROM dbo.FactSales AS f
        LEFT JOIN dbo.DimDate AS d ON d.DateKey = f.OrderDateKey
        LEFT JOIN dbo.DimProduct AS p ON p.ProductKey = f.ProductKey
        LEFT JOIN dbo.DimStore AS s ON s.StoreKey = f.StoreKey
        LEFT JOIN dbo.DimStaff AS sf ON sf.StaffKey = f.StaffKey
        LEFT JOIN dbo.DimCustomer AS c ON c.CustomerKey = f.CustomerKey
        LEFT JOIN dbo.DimOrderStatus AS st ON st.OrderStatusKey = f.OrderStatusKey
        WHERE d.DateKey IS NULL OR p.ProductKey IS NULL OR s.StoreKey IS NULL
           OR sf.StaffKey IS NULL OR c.CustomerKey IS NULL OR st.OrderStatusKey IS NULL)
       OR EXISTS
       (SELECT 1 FROM dbo.FactSales
        WHERE Quantity <= 0 OR DiscountRate NOT BETWEEN 0 AND 1 OR UnitPrice < 0
           OR GrossAmount <> DiscountAmount + NetAmount
           OR GrossAmount <> Quantity * UnitPrice
           OR DiscountAmount <> CAST(Quantity * UnitPrice * DiscountRate AS decimal(19,4)))
        THROW 51204, 'Fact grain, foreign-key coverage, or monetary formulas failed validation.', 1;

    DECLARE @StartDate date, @EndDate date;
    SELECT @StartDate = DATEFROMPARTS(YEAR(MIN(FullDate)), 1, 1),
           @EndDate = DATEFROMPARTS(YEAR(MAX(FullDate)), 12, 31)
    FROM
    (
        SELECT order_date AS FullDate FROM BikeStores.sales.orders
        UNION ALL SELECT required_date FROM BikeStores.sales.orders
        UNION ALL SELECT shipped_date FROM BikeStores.sales.orders WHERE shipped_date IS NOT NULL
    ) AS RoleDates;
    IF (SELECT MIN(FullDate) FROM dbo.DimDate) <> @StartDate
       OR (SELECT MAX(FullDate) FROM dbo.DimDate) <> @EndDate
       OR (SELECT COUNT_BIG(*) FROM dbo.DimDate) <> DATEDIFF(day, @StartDate, @EndDate) + 1
       OR EXISTS
       (SELECT 1 FROM dbo.DimDate
        WHERE DateKey <> CONVERT(int, CONVERT(char(8), FullDate, 112))
           OR CalendarYear <> YEAR(FullDate) OR QuarterNumber <> DATEPART(quarter, FullDate)
           OR YearQuarterKey <> YEAR(FullDate) * 10 + DATEPART(quarter, FullDate)
           OR YearQuarterLabel <> CONCAT(YEAR(FullDate), '-Q', DATEPART(quarter, FullDate))
           OR MonthNumber <> MONTH(FullDate) OR YearMonthKey <> YEAR(FullDate) * 100 + MONTH(FullDate)
           OR YearMonthLabel <> CONVERT(char(7), FullDate, 120) OR DayOfMonth <> DAY(FullDate))
        THROW 51205, 'Date coverage or Year-Quarter-Month-Date hierarchy keys are invalid.', 1;

    IF EXISTS
       (SELECT ProductKey, ProductName, BrandKey, BrandName, CategoryKey, CategoryName, ModelYear FROM dbo.DimProduct
        EXCEPT
        SELECT p.product_id, p.product_name, p.brand_id, b.brand_name, p.category_id, c.category_name, p.model_year
        FROM BikeStores.production.products AS p
        JOIN BikeStores.production.brands AS b ON b.brand_id = p.brand_id
        JOIN BikeStores.production.categories AS c ON c.category_id = p.category_id)
       OR (SELECT COUNT_BIG(*) FROM BikeStores.production.products) <> 321
       OR EXISTS
       (SELECT StoreKey, StoreName, StoreCity, StoreState, StoreZipCode, StoreCityKey FROM dbo.DimStore
        EXCEPT
        SELECT store_id, store_name, COALESCE(NULLIF(city, ''), 'Unknown'),
               COALESCE(NULLIF(state, ''), 'Unknown'), COALESCE(NULLIF(zip_code, ''), 'Unknown'),
               CONCAT(COALESCE(NULLIF(state, ''), 'Unknown'), '|', COALESCE(NULLIF(city, ''), 'Unknown'))
        FROM BikeStores.sales.stores)
       OR (SELECT COUNT_BIG(*) FROM BikeStores.sales.stores) <> 3
       OR EXISTS
       (SELECT StaffKey, StaffName, IsActive, CurrentStoreKey, ManagerKey FROM dbo.DimStaff
        EXCEPT
        SELECT staff_id, CONCAT(first_name, ' ', last_name), active, store_id, manager_id FROM BikeStores.sales.staffs)
       OR (SELECT COUNT_BIG(*) FROM BikeStores.sales.staffs) <> 10
        THROW 51206, 'Product, store, or staff dimension differs from current source data. Reload with script 06.', 1;

    IF EXISTS
       (SELECT CustomerKey, CustomerName, CustomerCity, CustomerState, CustomerZipCode, CustomerCityKey FROM dbo.DimCustomer
        EXCEPT
        SELECT CustomerKey, CustomerName, CustomerCity, CustomerState, CustomerZipCode, CustomerCityKey
        FROM
        (
            SELECT customer_id AS CustomerKey, CONCAT(first_name, ' ', last_name) AS CustomerName,
                   COALESCE(NULLIF(city, ''), 'Unknown') AS CustomerCity,
                   COALESCE(NULLIF(state, ''), 'Unknown') AS CustomerState,
                   COALESCE(NULLIF(zip_code, ''), 'Unknown') AS CustomerZipCode,
                   CONCAT(COALESCE(NULLIF(state, ''), 'Unknown'), '|', COALESCE(NULLIF(city, ''), 'Unknown')) AS CustomerCityKey
            FROM BikeStores.sales.customers
            UNION ALL
            SELECT -1, 'Unknown customer', 'Unknown', 'Unknown', 'Unknown', 'UNKNOWN'
        ) AS ExpectedCustomers)
       OR (SELECT COUNT_BIG(*) FROM BikeStores.sales.customers) <> 1445
       OR NOT EXISTS
       (SELECT 1 FROM dbo.DimCustomer WHERE CustomerKey = -1 AND CustomerCityKey = 'UNKNOWN')
        THROW 51207, 'Customer dimension or its unknown member is invalid. Reload with script 06.', 1;

    IF EXISTS
       (SELECT OrderStatusKey, StatusName, StatusVietnamese FROM dbo.DimOrderStatus
        EXCEPT
        SELECT * FROM (VALUES
            (1, 'Pending', N'Chờ xử lý'), (2, 'Processing', N'Đang xử lý'),
            (3, 'Rejected', N'Bị từ chối'), (4, 'Completed', N'Hoàn tất')) AS s(k,n,v))
        THROW 51208, 'Order-status dimension differs from the four source statuses.', 1;

    SELECT i.order_id AS OrderID, i.item_id AS ItemID,
        CONVERT(int, CONVERT(char(8), o.order_date, 112)) AS OrderDateKey,
        i.product_id AS ProductKey, o.store_id AS StoreKey, o.staff_id AS StaffKey,
        COALESCE(o.customer_id, -1) AS CustomerKey, o.order_status AS OrderStatusKey,
        i.quantity AS Quantity, CAST(i.list_price AS decimal(19,4)) AS UnitPrice,
        i.discount AS DiscountRate,
        CAST(i.quantity * i.list_price AS decimal(19,4)) AS GrossAmount,
        CAST(i.quantity * i.list_price * i.discount AS decimal(19,4)) AS DiscountAmount,
        CAST(i.quantity * i.list_price * (CAST(1 AS decimal(4,2)) - i.discount) AS decimal(19,4)) AS NetAmount
    INTO #ExpectedFactSales
    FROM BikeStores.sales.order_items AS i JOIN BikeStores.sales.orders AS o ON o.order_id = i.order_id;

    IF (SELECT COUNT_BIG(*) FROM #ExpectedFactSales) <> 4722
       OR EXISTS
       (SELECT OrderID, ItemID, OrderDateKey, ProductKey, StoreKey, StaffKey, CustomerKey,
               OrderStatusKey, Quantity, UnitPrice, DiscountRate, GrossAmount, DiscountAmount, NetAmount
        FROM dbo.FactSales
        EXCEPT
        SELECT OrderID, ItemID, OrderDateKey, ProductKey, StoreKey, StaffKey, CustomerKey,
               OrderStatusKey, Quantity, UnitPrice, DiscountRate, GrossAmount, DiscountAmount, NetAmount
        FROM #ExpectedFactSales)
       OR EXISTS
       (SELECT OrderID, ItemID, OrderDateKey, ProductKey, StoreKey, StaffKey, CustomerKey,
               OrderStatusKey, Quantity, UnitPrice, DiscountRate, GrossAmount, DiscountAmount, NetAmount
        FROM #ExpectedFactSales
        EXCEPT
        SELECT OrderID, ItemID, OrderDateKey, ProductKey, StoreKey, StaffKey, CustomerKey,
               OrderStatusKey, Quantity, UnitPrice, DiscountRate, GrossAmount, DiscountAmount, NetAmount
        FROM dbo.FactSales)
        THROW 51209, 'Warehouse facts differ from source order lines. Reload with script 06.', 1;

    DECLARE @Lines bigint, @Units bigint, @Orders int, @Net decimal(19,4);
    SELECT @Lines = COUNT_BIG(*), @Units = SUM(CONVERT(bigint, Quantity)),
           @Orders = COUNT(DISTINCT OrderID), @Net = SUM(NetAmount)
    FROM dbo.FactSales WHERE OrderStatusKey = 4;
    IF @Lines <> 4214 OR @Units <> 6318 OR @Orders <> 1445
       OR @Net <> CAST(6662615.2441 AS decimal(19,4))
        THROW 51210, 'Completed sample measures differ from the expected 4214 lines, 6318 units, 1445 orders, and 6662615.2441 net sales.', 1;

    DROP TABLE #ExpectedFactSales;
    COMMIT TRANSACTION;
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;

    SELECT 'PASS: star schema matches source data' AS ValidationResult,
           @Lines AS CompletedLines, @Units AS CompletedUnits,
           @Orders AS CompletedOrders, @Net AS CompletedNetSales;
    SELECT st.OrderStatusKey, st.StatusName, COUNT_BIG(*) AS SalesLines,
           COUNT(DISTINCT f.OrderID) AS Orders, SUM(CONVERT(bigint, f.Quantity)) AS Units,
           SUM(f.NetAmount) AS NetAmount
    FROM dbo.FactSales AS f JOIN dbo.DimOrderStatus AS st ON st.OrderStatusKey = f.OrderStatusKey
    GROUP BY st.OrderStatusKey, st.StatusName ORDER BY st.OrderStatusKey;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
    THROW;
END CATCH;
