/*
BikeStores - các truy vấn phân tích đa chiều (ROLAP)
Chạy 03_olap_views.sql trước. Các câu lệnh bên dưới chỉ đọc dữ liệu.

Quy ước: doanh thu = NetAmount của đơn Completed (OrderStatusKey=4).
Giữ 4 chữ số thập phân trong phép tính, làm tròn 2 số ở bước trình bày.
Số đơn/khách distinct không cộng được qua các nhóm giao nhau; AOV và tỷ lệ
chiết khấu phải tính lại từ tổng tử số và mẫu số tại đúng mức tổng hợp.

2018 lệch trạng thái và phân bố thời gian: đơn Completed chỉ đến 31/03/2018.
Không diễn giải doanh thu cả 2018 giảm so với cả 2017 là suy giảm kinh doanh.
Chỉ tiêu tiền dùng đơn vị tiền trong dữ liệu; schema không ghi mã tiền tệ.

Tài liệu cú pháp ROLLUP/CUBE/GROUPING SETS và GROUPING:
https://learn.microsoft.com/en-us/sql/t-sql/queries/select-group-by-transact-sql
https://learn.microsoft.com/en-us/sql/t-sql/functions/grouping-transact-sql
*/
USE [BikeStores];
GO
SET NOCOUNT ON;

-- 01. KPI tổng thể của đơn hoàn tất, mọi năm trong bộ dữ liệu.
SELECT COUNT(DISTINCT f.OrderID) AS CompletedOrders,
       COUNT(DISTINCT CASE WHEN f.CustomerKey <> -1 THEN f.CustomerKey END) AS BuyingCustomers,
       SUM(f.Quantity) AS UnitsSold,
       CAST(SUM(f.GrossAmount) AS decimal(19,2)) AS GrossSales,
       CAST(SUM(f.DiscountAmount) AS decimal(19,2)) AS DiscountAmount,
       CAST(SUM(f.NetAmount) AS decimal(19,2)) AS NetSales,
       CAST(SUM(f.NetAmount) / NULLIF(COUNT(DISTINCT f.OrderID), 0)
            AS decimal(19,2)) AS AverageOrderValue,
       CAST(100.0 * SUM(f.DiscountAmount) / NULLIF(SUM(f.GrossAmount), 0)
            AS decimal(10,2)) AS WeightedDiscountPct
FROM analytics.FactSales AS f
WHERE f.OrderStatusKey = 4;

-- 02. Kiểm tra độ phủ năm/trạng thái và lịch tháng, dùng fact cấp đơn.
-- Không JOIN chi tiết hàng để tránh nhân số đơn theo số dòng sản phẩm.
SELECT d.CalendarYear, st.OrderStatusKey, st.StatusName,
       COUNT(*) AS Orders,
       MIN(d.FullDate) AS FirstOrderDate, MAX(d.FullDate) AS LastOrderDate,
       MAX(ship.FullDate) AS LastShippedDate
FROM analytics.FactOrders AS f
JOIN analytics.DimDate AS d ON d.DateKey = f.OrderDateKey
JOIN analytics.DimOrderStatus AS st ON st.OrderStatusKey = f.OrderStatusKey
LEFT JOIN analytics.DimDate AS ship ON ship.DateKey = f.ShippedDateKey
GROUP BY d.CalendarYear, st.OrderStatusKey, st.StatusName
ORDER BY d.CalendarYear, st.OrderStatusKey;

WITH Months AS
(
    SELECT DISTINCT CalendarYear, MonthNumber, YearMonthKey
    FROM analytics.DimDate
)
SELECT m.CalendarYear, m.MonthNumber, COUNT(f.OrderID) AS AllOrders,
       SUM(CASE WHEN f.OrderStatusKey = 4 THEN 1 ELSE 0 END) AS CompletedOrders,
       SUM(CASE WHEN f.OrderStatusKey = 1 THEN 1 ELSE 0 END) AS PendingOrders,
       SUM(CASE WHEN f.OrderStatusKey = 2 THEN 1 ELSE 0 END) AS ProcessingOrders,
       SUM(CASE WHEN f.OrderStatusKey = 3 THEN 1 ELSE 0 END) AS RejectedOrders
FROM Months AS m
LEFT JOIN analytics.DimDate AS d ON d.YearMonthKey = m.YearMonthKey
LEFT JOIN analytics.FactOrders AS f ON f.OrderDateKey = d.DateKey
GROUP BY m.CalendarYear, m.MonthNumber
ORDER BY m.CalendarYear, m.MonthNumber;

-- 03. PIVOT: cửa hàng trên hàng, năm trên cột. 2018 không cùng độ phủ trạng thái.
WITH SourceData AS
(
    SELECT s.StoreKey, s.StoreName, d.CalendarYear, f.NetAmount
    FROM analytics.FactSales AS f
    JOIN analytics.DimDate AS d ON d.DateKey = f.OrderDateKey
    JOIN analytics.DimStore AS s ON s.StoreKey = f.StoreKey
    WHERE f.OrderStatusKey = 4
)
SELECT StoreKey, StoreName,
       CAST(COALESCE([2016], 0) AS decimal(19,2)) AS Sales2016,
       CAST(COALESCE([2017], 0) AS decimal(19,2)) AS Sales2017,
       CAST(COALESCE([2018], 0) AS decimal(19,2)) AS Sales2018,
       CAST(COALESCE([2016], 0) + COALESCE([2017], 0) + COALESCE([2018], 0)
            AS decimal(19,2)) AS NetSales
FROM SourceData
PIVOT (SUM(NetAmount) FOR CalendarYear IN ([2016], [2017], [2018])) AS pv
ORDER BY NetSales DESC, StoreKey;

-- 04. ROLL-UP: tháng -> quý -> năm -> toàn bộ. NULL tổng hợp có cờ nhận diện.
SELECT d.CalendarYear, d.QuarterNumber, d.MonthNumber,
       GROUPING_ID(d.CalendarYear, d.QuarterNumber, d.MonthNumber) AS GroupingLevel,
       CASE WHEN GROUPING(d.CalendarYear) = 1 THEN N'Tổng toàn bộ'
            WHEN GROUPING(d.QuarterNumber) = 1 THEN N'Tổng năm'
            WHEN GROUPING(d.MonthNumber) = 1 THEN N'Tổng quý'
            ELSE N'Tháng' END AS LevelName,
       CAST(SUM(f.NetAmount) AS decimal(19,2)) AS NetSales,
       SUM(f.Quantity) AS UnitsSold, COUNT(DISTINCT f.OrderID) AS Orders
FROM analytics.FactSales AS f
JOIN analytics.DimDate AS d ON d.DateKey = f.OrderDateKey
WHERE f.OrderStatusKey = 4
GROUP BY ROLLUP(d.CalendarYear, d.QuarterNumber, d.MonthNumber)
ORDER BY d.CalendarYear, d.QuarterNumber, d.MonthNumber;

-- 05. CUBE: mọi tổ hợp tổng hợp Năm x Cửa hàng x Thương hiệu (8 mức).
-- GROUPING phân biệt dòng tổng với giá trị NULL thật; không cộng các dòng tổng.
SELECT d.CalendarYear, f.StoreKey, p.BrandKey,
       CASE WHEN GROUPING(f.StoreKey) = 1 THEN N'Tất cả cửa hàng'
            ELSE MAX(s.StoreName) END AS StoreName,
       CASE WHEN GROUPING(p.BrandKey) = 1 THEN N'Tất cả thương hiệu'
            ELSE MAX(p.BrandName) END AS BrandName,
       GROUPING(d.CalendarYear) AS IsAllYears,
       GROUPING(f.StoreKey) AS IsAllStores,
       GROUPING(p.BrandKey) AS IsAllBrands,
       GROUPING_ID(d.CalendarYear, f.StoreKey, p.BrandKey) AS GroupingLevel,
       CAST(SUM(f.NetAmount) AS decimal(19,2)) AS NetSales,
       COUNT(DISTINCT f.OrderID) AS Orders
FROM analytics.FactSales AS f
JOIN analytics.DimDate AS d ON d.DateKey = f.OrderDateKey
JOIN analytics.DimStore AS s ON s.StoreKey = f.StoreKey
JOIN analytics.DimProduct AS p ON p.ProductKey = f.ProductKey
WHERE f.OrderStatusKey = 4
GROUP BY CUBE(d.CalendarYear, f.StoreKey, p.BrandKey)
ORDER BY GroupingLevel, d.CalendarYear, f.StoreKey, p.BrandKey;

-- 06. GROUPING SETS: chỉ lấy Năm-Cửa hàng, Năm-Danh mục, Năm và tổng chung.
SELECT d.CalendarYear, f.StoreKey, p.CategoryKey,
       CASE WHEN GROUPING(f.StoreKey) = 1 THEN N'Tất cả cửa hàng'
            ELSE MAX(s.StoreName) END AS StoreName,
       CASE WHEN GROUPING(p.CategoryKey) = 1 THEN N'Tất cả danh mục'
            ELSE MAX(p.CategoryName) END AS CategoryName,
       GROUPING_ID(d.CalendarYear, f.StoreKey, p.CategoryKey) AS GroupingLevel,
       CAST(SUM(f.NetAmount) AS decimal(19,2)) AS NetSales,
       COUNT(DISTINCT f.OrderID) AS Orders
FROM analytics.FactSales AS f
JOIN analytics.DimDate AS d ON d.DateKey = f.OrderDateKey
JOIN analytics.DimStore AS s ON s.StoreKey = f.StoreKey
JOIN analytics.DimProduct AS p ON p.ProductKey = f.ProductKey
WHERE f.OrderStatusKey = 4
GROUP BY GROUPING SETS
    ((d.CalendarYear, f.StoreKey), (d.CalendarYear, p.CategoryKey), (d.CalendarYear), ())
ORDER BY GroupingLevel, d.CalendarYear, f.StoreKey, p.CategoryKey;

-- 07. SLICE: cố định năm 2017, phân tích Cửa hàng x Danh mục.
SELECT s.StoreKey, s.StoreName, p.CategoryKey, p.CategoryName,
       SUM(f.Quantity) AS UnitsSold,
       CAST(SUM(f.NetAmount) AS decimal(19,2)) AS NetSales,
       COUNT(DISTINCT f.OrderID) AS Orders
FROM analytics.FactSales AS f
JOIN analytics.DimDate AS d ON d.DateKey = f.OrderDateKey
JOIN analytics.DimStore AS s ON s.StoreKey = f.StoreKey
JOIN analytics.DimProduct AS p ON p.ProductKey = f.ProductKey
WHERE f.OrderStatusKey = 4 AND d.CalendarYear = 2017
GROUP BY s.StoreKey, s.StoreName, p.CategoryKey, p.CategoryName
ORDER BY s.StoreKey, NetSales DESC;

-- 08. DICE: Q1/2018, cửa hàng 1 hoặc 2, thương hiệu Trek hoặc Electra,
-- danh mục Electric Bikes hoặc Mountain Bikes; nhiều chiều được lọc cùng lúc.
SELECT s.StoreName, p.BrandName, p.CategoryName,
       SUM(f.Quantity) AS UnitsSold,
       CAST(SUM(f.NetAmount) AS decimal(19,2)) AS NetSales
FROM analytics.FactSales AS f
JOIN analytics.DimStore AS s ON s.StoreKey = f.StoreKey
JOIN analytics.DimProduct AS p ON p.ProductKey = f.ProductKey
WHERE f.OrderStatusKey = 4
  AND f.OrderDateKey >= 20180101 AND f.OrderDateKey < 20180401
  AND f.StoreKey IN (1, 2) AND p.BrandKey IN (9, 1) AND p.CategoryKey IN (5, 6)
GROUP BY s.StoreName, p.BrandName, p.CategoryName
ORDER BY s.StoreName, p.BrandName, p.CategoryName;

-- 09. DRILL-DOWN: từ Baldwin Bikes năm 2017 xuống quý rồi tháng.
SELECT d.CalendarYear, d.QuarterNumber, d.MonthNumber,
       CAST(SUM(f.NetAmount) AS decimal(19,2)) AS NetSales,
       COUNT(DISTINCT f.OrderID) AS Orders,
       CAST(SUM(f.NetAmount)/NULLIF(COUNT(DISTINCT f.OrderID), 0)
            AS decimal(19,2)) AS AverageOrderValue
FROM analytics.FactSales AS f
JOIN analytics.DimDate AS d ON d.DateKey = f.OrderDateKey
WHERE f.OrderStatusKey = 4 AND f.StoreKey = 2 AND d.CalendarYear = 2017
GROUP BY d.CalendarYear, d.QuarterNumber, d.MonthNumber
ORDER BY d.CalendarYear, d.QuarterNumber, d.MonthNumber;

-- 10. DRILL-THROUGH: xem tối đa 100 dòng giao dịch của ô Baldwin, tháng 03/2017.
SELECT TOP (100) f.OrderID, f.ItemID, d.FullDate AS OrderDate,
       p.ProductName, sf.StaffName, f.CustomerKey,
       f.Quantity, f.UnitPrice, f.DiscountRate, f.NetAmount
FROM analytics.FactSales AS f
JOIN analytics.DimDate AS d ON d.DateKey = f.OrderDateKey
JOIN analytics.DimProduct AS p ON p.ProductKey = f.ProductKey
JOIN analytics.DimStaff AS sf ON sf.StaffKey = f.StaffKey
WHERE f.OrderStatusKey = 4 AND f.StoreKey = 2
  AND f.OrderDateKey >= 20170301 AND f.OrderDateKey < 20170401
ORDER BY f.OrderDateKey, f.OrderID, f.ItemID;

-- 11. Top 10 tại từng mức Sản phẩm, Thương hiệu và Danh mục.
-- Distinct đơn được tính lại ở từng nhóm, không cộng từ các nhóm sản phẩm con.
WITH Grouped AS
(
    SELECT CASE WHEN GROUPING(p.ProductKey) = 0 THEN N'Sản phẩm'
                WHEN GROUPING(p.BrandKey) = 0 THEN N'Thương hiệu'
                ELSE N'Danh mục' END AS LevelName,
           CASE WHEN GROUPING(p.ProductKey) = 0 THEN p.ProductKey
                WHEN GROUPING(p.BrandKey) = 0 THEN p.BrandKey
                ELSE p.CategoryKey END AS EntityKey,
           CASE WHEN GROUPING(p.ProductKey) = 0 THEN MAX(p.ProductName)
                WHEN GROUPING(p.BrandKey) = 0 THEN MAX(p.BrandName)
                ELSE MAX(p.CategoryName) END AS EntityName,
           SUM(f.NetAmount) AS NetSales, SUM(f.Quantity) AS UnitsSold,
           COUNT(DISTINCT f.OrderID) AS Orders
    FROM analytics.FactSales AS f
    JOIN analytics.DimProduct AS p ON p.ProductKey = f.ProductKey
    WHERE f.OrderStatusKey = 4
    GROUP BY GROUPING SETS ((p.ProductKey), (p.BrandKey), (p.CategoryKey))
), Ranked AS
(
    SELECT *, RANK() OVER (PARTITION BY LevelName ORDER BY NetSales DESC) AS SalesRank,
           100.0*NetSales/NULLIF(SUM(NetSales) OVER (PARTITION BY LevelName), 0) AS SharePct
    FROM Grouped
)
SELECT LevelName, SalesRank, EntityKey, EntityName,
       CAST(NetSales AS decimal(19,2)) AS NetSales,
       UnitsSold, Orders, CAST(SharePct AS decimal(10,2)) AS SharePct
FROM Ranked WHERE SalesRank <= 10
ORDER BY LevelName, SalesRank, EntityKey;

-- 12. Nhân viên trong từng cửa hàng, dùng cửa hàng trên đơn hàng.
-- Doanh thu tuyệt đối không đo năng suất theo giờ hoặc hiệu quả lợi nhuận.
WITH StaffSales AS
(
    SELECT f.StoreKey, s.StoreName, f.StaffKey, sf.StaffName,
           SUM(f.NetAmount) AS NetSales, COUNT(DISTINCT f.OrderID) AS Orders
    FROM analytics.FactSales AS f
    JOIN analytics.DimStore AS s ON s.StoreKey = f.StoreKey
    JOIN analytics.DimStaff AS sf ON sf.StaffKey = f.StaffKey
    WHERE f.OrderStatusKey = 4
    GROUP BY f.StoreKey, s.StoreName, f.StaffKey, sf.StaffName
)
SELECT StoreKey, StoreName, StaffKey, StaffName,
       RANK() OVER (PARTITION BY StoreKey ORDER BY NetSales DESC) AS RankWithinStore,
       Orders, CAST(NetSales AS decimal(19,2)) AS NetSales,
       CAST(NetSales/NULLIF(Orders, 0) AS decimal(19,2)) AS AverageOrderValue,
       CAST(100.0*NetSales/NULLIF(SUM(NetSales) OVER (PARTITION BY StoreKey), 0)
            AS decimal(10,2)) AS StoreSharePct
FROM StaffSales
ORDER BY StoreKey, RankWithinStore, StaffKey;

-- 13. Địa lý KHÁCH HÀNG, không phải vị trí cửa hàng hoặc địa chỉ giao hàng.
SELECT c.CustomerState, c.CustomerCityKey, c.CustomerCity,
       COUNT(DISTINCT CASE WHEN f.CustomerKey <> -1 THEN f.CustomerKey END) AS BuyingCustomers,
       COUNT(DISTINCT f.OrderID) AS Orders,
       CAST(SUM(f.NetAmount) AS decimal(19,2)) AS NetSales,
       CAST(SUM(f.NetAmount)/NULLIF(COUNT(DISTINCT f.OrderID), 0)
            AS decimal(19,2)) AS AverageOrderValue
FROM analytics.FactSales AS f
LEFT JOIN analytics.DimCustomer AS c ON c.CustomerKey = f.CustomerKey
WHERE f.OrderStatusKey = 4
GROUP BY c.CustomerState, c.CustomerCityKey, c.CustomerCity
ORDER BY NetSales DESC, c.CustomerState, c.CustomerCityKey;

-- 14. Tồn kho: tổng độc lập, sau đó so với doanh số 2017 đã gom Store-Product.
-- Thiếu bản ghi tồn khác với có bản ghi và quantity=0.
-- Số tồn không có ngày quan sát, nên không tính vòng quay hoặc số ngày đủ hàng.
SELECT s.StoreKey, s.StoreName, COUNT(i.ProductKey) AS ObservedStockRows,
       (SELECT COUNT(*) FROM analytics.DimProduct)-COUNT(i.ProductKey) AS MissingStockRows,
       SUM(CASE WHEN i.OnHandQuantity = 0 THEN 1 ELSE 0 END) AS ZeroStockRows,
       SUM(CASE WHEN i.ProductKey IS NOT NULL AND i.OnHandQuantity IS NULL THEN 1 ELSE 0 END)
           AS UnknownQuantityRows,
       SUM(i.OnHandQuantity) AS KnownOnHandQuantity
FROM analytics.DimStore AS s
LEFT JOIN analytics.FactInventory AS i ON i.StoreKey = s.StoreKey
GROUP BY s.StoreKey, s.StoreName
ORDER BY s.StoreKey;

WITH ProductSales AS
(
    SELECT StoreKey, ProductKey, SUM(Quantity) AS UnitsSold2017,
           SUM(NetAmount) AS NetSales2017
    FROM analytics.FactSales
    WHERE OrderStatusKey = 4 AND OrderDateKey >= 20170101 AND OrderDateKey < 20180101
    GROUP BY StoreKey, ProductKey
)
SELECT TOP (100) s.StoreKey, s.StoreName, p.ProductKey, p.ProductName,
       p.CategoryName, p.BrandName, i.OnHandQuantity,
       CASE WHEN i.ProductKey IS NULL THEN N'Không có dòng tồn kho'
            WHEN i.OnHandQuantity IS NULL THEN N'Chưa biết số lượng'
            WHEN i.OnHandQuantity = 0 THEN N'Tồn bằng 0'
            ELSE N'Có tồn dương' END AS StockObservation,
       COALESCE(ps.UnitsSold2017, 0) AS UnitsSold2017,
       CAST(COALESCE(ps.NetSales2017, 0) AS decimal(19,2)) AS NetSales2017
FROM analytics.DimStore AS s CROSS JOIN analytics.DimProduct AS p
LEFT JOIN analytics.FactInventory AS i ON i.StoreKey = s.StoreKey AND i.ProductKey = p.ProductKey
LEFT JOIN ProductSales AS ps ON ps.StoreKey = s.StoreKey AND ps.ProductKey = p.ProductKey
ORDER BY CASE WHEN i.ProductKey IS NULL THEN 0 WHEN i.OnHandQuantity = 0 THEN 1 ELSE 2 END,
         COALESCE(ps.UnitsSold2017, 0) DESC, s.StoreKey, p.ProductKey;

-- 15. So sánh cùng kỳ: cả năm 2017/2016; Q1/2017/2016 và Q1/2018/2017.
-- Không đưa cả năm 2018 vào phép tính tăng trưởng năm.
WITH Periods AS
(
    SELECT PeriodType, PeriodYear, StartKey, EndExclusiveKey
    FROM (VALUES
        (CAST(N'Cả năm' AS nvarchar(10)), 2016, 20160101, 20170101),
        (N'Cả năm', 2017, 20170101, 20180101),
        (N'Quý 1', 2016, 20160101, 20160401),
        (N'Quý 1', 2017, 20170101, 20170401),
        (N'Quý 1', 2018, 20180101, 20180401)
    ) AS p(PeriodType, PeriodYear, StartKey, EndExclusiveKey)
), Totals AS
(
    SELECT p.PeriodType, p.PeriodYear, COALESCE(SUM(f.NetAmount), 0) AS NetSales,
           COUNT(DISTINCT f.OrderID) AS Orders, COALESCE(SUM(f.Quantity), 0) AS UnitsSold,
           MIN(f.OrderDateKey) AS FirstCompletedOrderKey,
           MAX(f.OrderDateKey) AS LastCompletedOrderKey
    FROM Periods AS p
    LEFT JOIN analytics.FactSales AS f ON f.OrderStatusKey = 4
      AND f.OrderDateKey >= p.StartKey AND f.OrderDateKey < p.EndExclusiveKey
    GROUP BY p.PeriodType, p.PeriodYear
), Compared AS
(
    SELECT *, LAG(NetSales) OVER (PARTITION BY PeriodType ORDER BY PeriodYear) AS PriorYearSales
    FROM Totals
)
SELECT PeriodType, PeriodYear, Orders, UnitsSold,
       CAST(NetSales AS decimal(19,2)) AS NetSales,
       CAST(PriorYearSales AS decimal(19,2)) AS PriorYearSales,
       CAST(100.0*(NetSales-PriorYearSales)/NULLIF(PriorYearSales, 0)
            AS decimal(10,2)) AS GrowthPct,
       FirstCompletedOrderKey, LastCompletedOrderKey
FROM Compared
ORDER BY PeriodType, PeriodYear;
GO
