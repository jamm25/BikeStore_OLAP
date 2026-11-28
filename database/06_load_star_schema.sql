/*
BikeStores -> BikeStoresDW: ETL bang SQL, khong can Python/CSV.
Chay 05_create_star_schema.sql truoc; bo nguon phai la dung mau BikeStores.

Full-load lap lai an toan: chi DELETE du lieu trong 7 bang kho da duoc danh dau
so huu, sau khi da kiem tra nguon; nap lai trong mot transaction. Neu loi thi
ROLLBACK tra lai du lieu kho truoc do. Khong sua/xoa bat ky dong nguon nao.
Khoa dimension giu khoa nguon, thuoc tinh duoc nap lai Type 1; khong co SCD.
*/
USE [BikeStoresDW];
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF DB_NAME() <> N'BikeStoresDW'
    THROW 51100, 'Select BikeStoresDW before running the warehouse load.', 1;
IF DB_ID(N'BikeStores') IS NULL
    THROW 51101, 'Source database BikeStores was not found. Run source scripts 01 and 02 first.', 1;
IF NOT EXISTS
(
    SELECT 1 FROM sys.extended_properties
    WHERE class = 0 AND name = N'BikeStoresDW.ManagedBy'
      AND CONVERT(nvarchar(128), value) = N'BikeStoresOLAP.StarSchema.v1'
)
    THROW 51102, 'Warehouse ownership check failed. No data was changed.', 1;

DECLARE @Tables TABLE (TableName sysname PRIMARY KEY);
INSERT @Tables VALUES
    (N'DimDate'), (N'DimProduct'), (N'DimStore'), (N'DimStaff'),
    (N'DimCustomer'), (N'DimOrderStatus'), (N'FactSales');
IF EXISTS
(
    SELECT 1 FROM @Tables AS e
    WHERE NOT EXISTS
    (
        SELECT 1 FROM sys.tables AS t
        JOIN sys.extended_properties AS p ON p.class = 1 AND p.major_id = t.object_id AND p.minor_id = 0
        WHERE t.schema_id = SCHEMA_ID(N'dbo') AND t.name = e.TableName
          AND p.name = N'BikeStoresDW.ManagedBy'
          AND CONVERT(nvarchar(128), p.value) = N'BikeStoresOLAP.StarSchema.v1'
    )
)
    THROW 51103, 'A target table is missing or is not owned by this project. Run script 05; no data was changed.', 1;

-- DML triggers could change unrelated objects; refuse them on these ETL targets.
IF EXISTS
(
    SELECT 1 FROM sys.triggers AS tr
    JOIN sys.tables AS t ON t.object_id = tr.parent_id
    JOIN @Tables AS e ON e.TableName = t.name
    WHERE t.schema_id = SCHEMA_ID(N'dbo') AND tr.is_disabled = 0
)
    THROW 51104, 'An enabled trigger exists on a warehouse target. Inspect it before loading; no data was changed.', 1;

-- A foreign table must not be affected by cascade deletes on ETL targets.
IF EXISTS
(
    SELECT 1 FROM sys.foreign_keys AS fk
    JOIN sys.tables AS referenced ON referenced.object_id = fk.referenced_object_id
    JOIN @Tables AS e ON e.TableName = referenced.name
    JOIN sys.tables AS referencing ON referencing.object_id = fk.parent_object_id
    WHERE referenced.schema_id = SCHEMA_ID(N'dbo')
      AND (referencing.schema_id <> SCHEMA_ID(N'dbo')
           OR NOT EXISTS (SELECT 1 FROM @Tables WHERE TableName = referencing.name))
)
    THROW 51111, 'A table outside the managed warehouse references an ETL target. No data was changed.', 1;

BEGIN TRY
    SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
    BEGIN TRANSACTION;
    DECLARE @LockResult int;
    EXEC @LockResult = sys.sp_getapplock
        @Resource=N'BikeStoresDW.StarSchema.FullLoad', @LockMode=N'Exclusive',
        @LockOwner=N'Transaction', @LockTimeout=10000;
    IF @LockResult < 0
        THROW 51105, 'Another warehouse load is running. Retry after it finishes.', 1;

    -- Source locks keep all staged tables from different moments being mixed.
    SELECT brand_id, brand_name INTO #SourceBrands FROM BikeStores.production.brands WITH (HOLDLOCK);
    SELECT category_id, category_name INTO #SourceCategories FROM BikeStores.production.categories WITH (HOLDLOCK);
    SELECT product_id, product_name, brand_id, category_id, model_year
        INTO #SourceProducts FROM BikeStores.production.products WITH (HOLDLOCK);
    SELECT customer_id, first_name, last_name, city, state, zip_code
        INTO #SourceCustomers FROM BikeStores.sales.customers WITH (HOLDLOCK);
    SELECT store_id, store_name, city, state, zip_code
        INTO #SourceStores FROM BikeStores.sales.stores WITH (HOLDLOCK);
    SELECT staff_id, first_name, last_name, active, store_id, manager_id
        INTO #SourceStaff FROM BikeStores.sales.staffs WITH (HOLDLOCK);
    SELECT order_id, customer_id, order_status, order_date, required_date, shipped_date, store_id, staff_id
        INTO #SourceOrders FROM BikeStores.sales.orders WITH (HOLDLOCK);
    SELECT order_id, item_id, product_id, quantity, list_price, discount
        INTO #SourceItems FROM BikeStores.sales.order_items WITH (HOLDLOCK);

    IF (SELECT COUNT_BIG(*) FROM #SourceBrands) <> 9
       OR (SELECT COUNT_BIG(*) FROM #SourceCategories) <> 7
       OR (SELECT COUNT_BIG(*) FROM #SourceProducts) <> 321
       OR (SELECT COUNT_BIG(*) FROM #SourceCustomers) <> 1445
       OR (SELECT COUNT_BIG(*) FROM #SourceStores) <> 3
       OR (SELECT COUNT_BIG(*) FROM #SourceStaff) <> 10
       OR (SELECT COUNT_BIG(*) FROM #SourceOrders) <> 1615
       OR (SELECT COUNT_BIG(*) FROM #SourceItems) <> 4722
        THROW 51106, 'Source row counts differ from the supplied sample. The warehouse was not changed.', 1;

    IF EXISTS
       (SELECT 1 FROM #SourceProducts AS p
        LEFT JOIN #SourceBrands AS b ON b.brand_id = p.brand_id
        LEFT JOIN #SourceCategories AS c ON c.category_id = p.category_id
        WHERE b.brand_id IS NULL OR c.category_id IS NULL)
       OR EXISTS
       (SELECT 1 FROM #SourceItems AS i
        LEFT JOIN #SourceOrders AS o ON o.order_id = i.order_id
        LEFT JOIN #SourceProducts AS p ON p.product_id = i.product_id
        WHERE o.order_id IS NULL OR p.product_id IS NULL)
       OR EXISTS
       (SELECT 1 FROM #SourceOrders AS o
        LEFT JOIN #SourceCustomers AS c ON c.customer_id = o.customer_id
        LEFT JOIN #SourceStores AS s ON s.store_id = o.store_id
        LEFT JOIN #SourceStaff AS f ON f.staff_id = o.staff_id
        WHERE (o.customer_id IS NOT NULL AND c.customer_id IS NULL)
           OR s.store_id IS NULL OR f.staff_id IS NULL
           OR o.order_status NOT BETWEEN 1 AND 4 OR o.order_date IS NULL)
       OR EXISTS
       (SELECT 1 FROM #SourceStaff AS f
        LEFT JOIN #SourceStores AS s ON s.store_id = f.store_id
        LEFT JOIN #SourceStaff AS m ON m.staff_id = f.manager_id
        WHERE s.store_id IS NULL OR (f.manager_id IS NOT NULL AND m.staff_id IS NULL))
       OR EXISTS (SELECT 1 FROM #SourceCustomers WHERE customer_id <= 0)
       OR EXISTS (SELECT 1 FROM #SourceItems WHERE quantity <= 0 OR list_price < 0 OR discount NOT BETWEEN 0 AND 1)
        THROW 51107, 'Source key relationships or measure values are invalid. The warehouse was not changed.', 1;

    SELECT i.order_id AS OrderID, i.item_id AS ItemID,
        CONVERT(int, CONVERT(char(8), o.order_date, 112)) AS OrderDateKey,
        i.product_id AS ProductKey, o.store_id AS StoreKey, o.staff_id AS StaffKey,
        COALESCE(o.customer_id, -1) AS CustomerKey, o.order_status AS OrderStatusKey,
        i.quantity AS Quantity, CAST(i.list_price AS decimal(19,4)) AS UnitPrice,
        i.discount AS DiscountRate,
        CAST(i.quantity * i.list_price AS decimal(19,4)) AS GrossAmount,
        CAST(i.quantity * i.list_price * i.discount AS decimal(19,4)) AS DiscountAmount,
        CAST(i.quantity * i.list_price * (CAST(1 AS decimal(4,2)) - i.discount) AS decimal(19,4)) AS NetAmount
    INTO #StageFactSales
    FROM #SourceItems AS i JOIN #SourceOrders AS o ON o.order_id = i.order_id;

    DECLARE @SourceNet decimal(19,4), @SourceUnits bigint, @CompletedLines bigint;
    SELECT @SourceNet = SUM(NetAmount), @SourceUnits = SUM(CONVERT(bigint, Quantity)),
           @CompletedLines = COUNT_BIG(*)
    FROM #StageFactSales WHERE OrderStatusKey = 4;
    IF (SELECT COUNT_BIG(*) FROM #StageFactSales) <> 4722
       OR @CompletedLines <> 4214 OR @SourceUnits <> 6318
       OR @SourceNet <> CAST(6662615.2441 AS decimal(19,4))
        THROW 51108, 'Source sample totals do not reconcile. Expected completed sales 6662615.2441, units 6318, lines 4214. The warehouse was not changed.', 1;

    -- Only the seven explicitly owned warehouse tables are replaced.
    DELETE FROM dbo.FactSales;
    DELETE FROM dbo.DimDate;
    DELETE FROM dbo.DimProduct;
    DELETE FROM dbo.DimStore;
    DELETE FROM dbo.DimStaff;
    DELETE FROM dbo.DimCustomer;
    DELETE FROM dbo.DimOrderStatus;

    DECLARE @StartDate date, @EndDate date;
    SELECT @StartDate = DATEFROMPARTS(YEAR(MIN(FullDate)), 1, 1),
           @EndDate = DATEFROMPARTS(YEAR(MAX(FullDate)), 12, 31)
    FROM
    (
        SELECT order_date AS FullDate FROM #SourceOrders
        UNION ALL SELECT required_date FROM #SourceOrders
        UNION ALL SELECT shipped_date FROM #SourceOrders WHERE shipped_date IS NOT NULL
    ) AS RoleDates;
    ;WITH Calendar AS
    (
        SELECT @StartDate AS FullDate
        UNION ALL
        SELECT DATEADD(day, 1, FullDate) FROM Calendar WHERE FullDate < @EndDate
    )
    INSERT dbo.DimDate
        (DateKey, FullDate, CalendarYear, QuarterNumber, YearQuarterKey,
         YearQuarterLabel, MonthNumber, YearMonthKey, YearMonthLabel, DayOfMonth)
    SELECT CONVERT(int, CONVERT(char(8), FullDate, 112)), FullDate,
        YEAR(FullDate), DATEPART(quarter, FullDate), YEAR(FullDate) * 10 + DATEPART(quarter, FullDate),
        CONCAT(YEAR(FullDate), '-Q', DATEPART(quarter, FullDate)),
        MONTH(FullDate), YEAR(FullDate) * 100 + MONTH(FullDate), CONVERT(char(7), FullDate, 120), DAY(FullDate)
    FROM Calendar OPTION (MAXRECURSION 0);

    INSERT dbo.DimProduct (ProductKey, ProductName, BrandKey, BrandName, CategoryKey, CategoryName, ModelYear)
    SELECT p.product_id, p.product_name, p.brand_id, b.brand_name,
        p.category_id, c.category_name, p.model_year
    FROM #SourceProducts AS p
    JOIN #SourceBrands AS b ON b.brand_id = p.brand_id
    JOIN #SourceCategories AS c ON c.category_id = p.category_id;

    INSERT dbo.DimStore (StoreKey, StoreName, StoreCity, StoreState, StoreZipCode, StoreCityKey)
    SELECT store_id, store_name,
        COALESCE(NULLIF(city, ''), 'Unknown'), COALESCE(NULLIF(state, ''), 'Unknown'),
        COALESCE(NULLIF(zip_code, ''), 'Unknown'),
        CONCAT(COALESCE(NULLIF(state, ''), 'Unknown'), '|', COALESCE(NULLIF(city, ''), 'Unknown'))
    FROM #SourceStores;

    INSERT dbo.DimStaff (StaffKey, StaffName, IsActive, CurrentStoreKey, ManagerKey)
    SELECT staff_id, CONCAT(first_name, ' ', last_name), active, store_id, manager_id FROM #SourceStaff;

    INSERT dbo.DimCustomer (CustomerKey, CustomerName, CustomerCity, CustomerState, CustomerZipCode, CustomerCityKey)
    SELECT customer_id, CONCAT(first_name, ' ', last_name),
        COALESCE(NULLIF(city, ''), 'Unknown'), COALESCE(NULLIF(state, ''), 'Unknown'),
        COALESCE(NULLIF(zip_code, ''), 'Unknown'),
        CONCAT(COALESCE(NULLIF(state, ''), 'Unknown'), '|', COALESCE(NULLIF(city, ''), 'Unknown'))
    FROM #SourceCustomers;
    INSERT dbo.DimCustomer VALUES (-1, 'Unknown customer', 'Unknown', 'Unknown', 'Unknown', 'UNKNOWN');

    INSERT dbo.DimOrderStatus (OrderStatusKey, StatusName, StatusVietnamese) VALUES
        (1, 'Pending', N'Chờ xử lý'), (2, 'Processing', N'Đang xử lý'),
        (3, 'Rejected', N'Bị từ chối'), (4, 'Completed', N'Hoàn tất');

    INSERT dbo.FactSales
        (OrderID, ItemID, OrderDateKey, ProductKey, StoreKey, StaffKey, CustomerKey,
         OrderStatusKey, Quantity, UnitPrice, DiscountRate, GrossAmount, DiscountAmount, NetAmount)
    SELECT OrderID, ItemID, OrderDateKey, ProductKey, StoreKey, StaffKey, CustomerKey,
        OrderStatusKey, Quantity, UnitPrice, DiscountRate, GrossAmount, DiscountAmount, NetAmount
    FROM #StageFactSales;

    IF (SELECT COUNT_BIG(*) FROM dbo.FactSales) <> (SELECT COUNT_BIG(*) FROM #StageFactSales)
       OR (SELECT COUNT_BIG(*) FROM dbo.DimProduct) <> (SELECT COUNT_BIG(*) FROM #SourceProducts)
       OR (SELECT COUNT_BIG(*) FROM dbo.DimStore) <> (SELECT COUNT_BIG(*) FROM #SourceStores)
       OR (SELECT COUNT_BIG(*) FROM dbo.DimStaff) <> (SELECT COUNT_BIG(*) FROM #SourceStaff)
       OR (SELECT COUNT_BIG(*) FROM dbo.DimCustomer) <> 1 + (SELECT COUNT_BIG(*) FROM #SourceCustomers)
       OR (SELECT COUNT_BIG(*) FROM dbo.DimOrderStatus) <> 4
       OR (SELECT COUNT_BIG(*) FROM dbo.DimDate) <> 1 + DATEDIFF(day, @StartDate, @EndDate)
       OR (SELECT SUM(NetAmount) FROM dbo.FactSales WHERE OrderStatusKey = 4) <> @SourceNet
       OR (SELECT SUM(CONVERT(bigint, Quantity)) FROM dbo.FactSales WHERE OrderStatusKey = 4) <> @SourceUnits
        THROW 51109, 'Loaded warehouse counts or totals do not match staged source data. The load was rolled back.', 1;

    IF EXISTS
       (SELECT OrderID, ItemID, OrderDateKey, ProductKey, StoreKey, StaffKey, CustomerKey,
               OrderStatusKey, Quantity, UnitPrice, DiscountRate, GrossAmount, DiscountAmount, NetAmount
        FROM dbo.FactSales
        EXCEPT
        SELECT OrderID, ItemID, OrderDateKey, ProductKey, StoreKey, StaffKey, CustomerKey,
               OrderStatusKey, Quantity, UnitPrice, DiscountRate, GrossAmount, DiscountAmount, NetAmount
        FROM #StageFactSales)
       OR EXISTS
       (SELECT OrderID, ItemID, OrderDateKey, ProductKey, StoreKey, StaffKey, CustomerKey,
               OrderStatusKey, Quantity, UnitPrice, DiscountRate, GrossAmount, DiscountAmount, NetAmount
        FROM #StageFactSales
        EXCEPT
        SELECT OrderID, ItemID, OrderDateKey, ProductKey, StoreKey, StaffKey, CustomerKey,
               OrderStatusKey, Quantity, UnitPrice, DiscountRate, GrossAmount, DiscountAmount, NetAmount
        FROM dbo.FactSales)
        THROW 51110, 'A fact row differs from source data. The load was rolled back.', 1;

    DROP TABLE #StageFactSales;
    DROP TABLE #SourceItems;
    DROP TABLE #SourceOrders;
    DROP TABLE #SourceStaff;
    DROP TABLE #SourceStores;
    DROP TABLE #SourceCustomers;
    DROP TABLE #SourceProducts;
    DROP TABLE #SourceCategories;
    DROP TABLE #SourceBrands;

    COMMIT TRANSACTION;
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;

    SELECT 'Warehouse loaded and reconciled' AS Result,
        (SELECT COUNT(*) FROM dbo.DimDate) AS DateRows,
        (SELECT COUNT(*) FROM dbo.DimProduct) AS Products,
        (SELECT COUNT(*) FROM dbo.DimStore) AS Stores,
        (SELECT COUNT(*) FROM dbo.DimStaff) AS Staff,
        (SELECT COUNT(*) FROM dbo.DimCustomer) AS CustomersIncludingUnknown,
        (SELECT COUNT(*) FROM dbo.FactSales) AS AllSalesLines,
        @CompletedLines AS CompletedLines, @SourceUnits AS CompletedUnits, @SourceNet AS CompletedNetSales;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
    THROW;
END CATCH;
