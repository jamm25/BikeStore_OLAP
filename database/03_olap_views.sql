/*
BikeStores - mô hình phân tích đa chiều bằng view (ROLAP)

Chạy sau khi đã tạo và nạp BikeStores; cần SQL Server 2016 SP1 trở lên.
Script chỉ tạo schema analytics và các view, không sửa dữ liệu nguồn.
Đây là mô hình logic dùng khóa nguồn, chưa phải kho dữ liệu vật lý hay SSAS cube.
Các thuộc tính chiều phản ánh giá trị hiện có; không có lịch sử SCD.

Grain:
  FactSales     : một dòng chi tiết đơn hàng (OrderID, ItemID), mọi trạng thái.
  FactOrders    : một đơn hàng (OrderID), dùng đếm đơn và phân tích gửi hàng.
  FactInventory : một cặp cửa hàng-sản phẩm, thời điểm tồn kho không được cung cấp.

Doanh thu phân tích = SUM(NetAmount) với OrderStatusKey = 4.
Đây là giá trị bán sau chiết khấu, không phải lợi nhuận hay tiền đã thu.
Không làm tròn tiền từng dòng trước khi cộng; chỉ làm tròn ở kết quả hiển thị.

Tham khảo khái niệm measures/dimensions:
https://learn.microsoft.com/en-us/analysis-services/multidimensional-models/measures-and-measure-groups
*/
USE [BikeStores];
GO
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF SCHEMA_ID(N'analytics') IS NULL
    EXEC(N'CREATE SCHEMA analytics AUTHORIZATION dbo;');
GO

CREATE OR ALTER VIEW analytics.DimDate
AS
WITH RoleDates AS
(
    SELECT order_date AS FullDate FROM sales.orders
    UNION ALL
    SELECT required_date FROM sales.orders
    UNION ALL
    SELECT shipped_date FROM sales.orders WHERE shipped_date IS NOT NULL
), Bounds AS
(
    SELECT DATEFROMPARTS(YEAR(MIN(FullDate)), 1, 1) AS StartDate,
           DATEFROMPARTS(YEAR(MAX(FullDate)), 12, 31) AS EndDate
    FROM RoleDates
), Digits AS
(
    SELECT n FROM (VALUES (0),(1),(2),(3),(4),(5),(6),(7),(8),(9)) AS d(n)
), Tally AS
(
    -- 0..9999 ngày, đủ cho bộ mẫu 2016-2018. Mở rộng nếu dùng > 27 năm.
    SELECT d0.n + 10*d1.n + 100*d2.n + 1000*d3.n AS n
    FROM Digits AS d0 CROSS JOIN Digits AS d1
    CROSS JOIN Digits AS d2 CROSS JOIN Digits AS d3
), Calendar AS
(
    SELECT DATEADD(day, t.n, b.StartDate) AS FullDate
    FROM Bounds AS b CROSS JOIN Tally AS t
    WHERE b.StartDate IS NOT NULL
      AND t.n <= DATEDIFF(day, b.StartDate, b.EndDate)
)
SELECT CONVERT(int, CONVERT(char(8), FullDate, 112)) AS DateKey,
       FullDate,
       YEAR(FullDate) AS CalendarYear,
       DATEPART(quarter, FullDate) AS QuarterNumber,
       YEAR(FullDate)*10 + DATEPART(quarter, FullDate) AS YearQuarterKey,
       MONTH(FullDate) AS MonthNumber,
       YEAR(FullDate)*100 + MONTH(FullDate) AS YearMonthKey,
       CONVERT(char(7), FullDate, 120) AS YearMonthLabel,
       DATEFROMPARTS(YEAR(FullDate), MONTH(FullDate), 1) AS MonthStartDate,
       DAY(FullDate) AS DayOfMonth,
       -- Thứ hai=1,...,chủ nhật=7, không phụ thuộc SET DATEFIRST.
       ((DATEDIFF(day, CONVERT(date, '19000101', 112), FullDate) % 7)+7)%7+1
           AS IsoDayOfWeek
FROM Calendar;
GO

CREATE OR ALTER VIEW analytics.DimProduct
AS
SELECT p.product_id AS ProductKey, p.product_name AS ProductName,
       p.brand_id AS BrandKey, b.brand_name AS BrandName,
       p.category_id AS CategoryKey, c.category_name AS CategoryName,
       p.model_year AS ModelYear, p.list_price AS CurrentListPrice
FROM production.products AS p
JOIN production.brands AS b ON b.brand_id = p.brand_id
JOIN production.categories AS c ON c.category_id = p.category_id;
GO
-- Hai nhánh riêng: Category -> Product và Brand -> Product.
-- Không định nghĩa Brand -> Category vì quan hệ đó không phải một-nhiều.

CREATE OR ALTER VIEW analytics.DimStore
AS
SELECT store_id AS StoreKey, store_name AS StoreName,
       city AS StoreCity, state AS StoreState, zip_code AS StoreZipCode,
       CONCAT(state, '|', city) AS StoreCityKey
FROM sales.stores;
GO

CREATE OR ALTER VIEW analytics.DimStaff
AS
SELECT staff_id AS StaffKey,
       CONCAT(first_name, ' ', last_name) AS StaffName,
       active AS IsActive, store_id AS CurrentStoreKey,
       manager_id AS ManagerKey
FROM sales.staffs;
GO
-- FactSales.StoreKey lấy từ orders; không suy ra từ CurrentStoreKey của nhân viên.
-- Manager có thể quản lý khác cửa hàng, không dùng Store -> Manager -> Staff.

CREATE OR ALTER VIEW analytics.DimCustomer
AS
SELECT customer_id AS CustomerKey,
       CAST(CONCAT(first_name, ' ', last_name) AS varchar(511)) AS CustomerName,
       city AS CustomerCity, state AS CustomerState,
       zip_code AS CustomerZipCode,
       CAST(CONCAT(state, '|', city) AS varchar(76)) AS CustomerCityKey
FROM sales.customers
UNION ALL
SELECT -1, CAST('Unknown customer' AS varchar(511)),
       CAST(NULL AS varchar(50)), CAST(NULL AS varchar(25)),
       CAST(NULL AS varchar(5)), CAST('UNKNOWN' AS varchar(76));
GO
-- CustomerKey=-1 giữ các đơn có customer_id NULL, không loại bỏ giao dịch.
-- Địa lý khách hàng khác địa lý cửa hàng và không phải địa chỉ giao hàng.

CREATE OR ALTER VIEW analytics.DimOrderStatus
AS
SELECT OrderStatusKey, StatusName, StatusVietnamese
FROM (VALUES
    (CAST(1 AS tinyint), CAST('Pending' AS varchar(10)), CAST(N'Chờ xử lý' AS nvarchar(20))),
    (CAST(2 AS tinyint), 'Processing', N'Đang xử lý'),
    (CAST(3 AS tinyint), 'Rejected', N'Bị từ chối'),
    (CAST(4 AS tinyint), 'Completed', N'Hoàn tất')
) AS s(OrderStatusKey, StatusName, StatusVietnamese);
GO

CREATE OR ALTER VIEW analytics.FactSales
AS
SELECT oi.order_id AS OrderID, oi.item_id AS ItemID,
       CONVERT(int, CONVERT(char(8), o.order_date, 112)) AS OrderDateKey,
       oi.product_id AS ProductKey, o.store_id AS StoreKey,
       o.staff_id AS StaffKey, COALESCE(o.customer_id, -1) AS CustomerKey,
       o.order_status AS OrderStatusKey, oi.quantity AS Quantity,
       CAST(oi.list_price AS decimal(19,4)) AS UnitPrice,
       oi.discount AS DiscountRate,
       CAST(oi.quantity * oi.list_price AS decimal(19,4)) AS GrossAmount,
       CAST(oi.quantity * oi.list_price * oi.discount AS decimal(19,4)) AS DiscountAmount,
       CAST(oi.quantity * oi.list_price * (CAST(1 AS decimal(4,2)) - oi.discount)
            AS decimal(19,4)) AS NetAmount
FROM sales.order_items AS oi
JOIN sales.orders AS o ON o.order_id = oi.order_id;
GO

CREATE OR ALTER VIEW analytics.FactOrders
AS
SELECT o.order_id AS OrderID,
       CONVERT(int, CONVERT(char(8), o.order_date, 112)) AS OrderDateKey,
       CONVERT(int, CONVERT(char(8), o.required_date, 112)) AS RequiredDateKey,
       CONVERT(int, CONVERT(char(8), o.shipped_date, 112)) AS ShippedDateKey,
       o.store_id AS StoreKey, o.staff_id AS StaffKey,
       COALESCE(o.customer_id, -1) AS CustomerKey,
       o.order_status AS OrderStatusKey,
       CAST(1 AS int) AS OrderCount,
       CASE WHEN o.shipped_date IS NOT NULL THEN 1 ELSE 0 END AS ShippedOrderCount,
       DATEDIFF(day, o.order_date, o.shipped_date) AS DaysToShip,
       CASE WHEN o.shipped_date IS NULL THEN CAST(NULL AS tinyint)
            WHEN o.shipped_date > o.required_date THEN CAST(1 AS tinyint)
            ELSE CAST(0 AS tinyint) END AS IsShippedLate
FROM sales.orders AS o;
GO
-- ShippedDate là ngày gửi, không phải ngày khách nhận hàng.
-- Muốn đếm đơn theo sản phẩm: COUNT(DISTINCT FactSales.OrderID), không SUM(OrderCount).

CREATE OR ALTER VIEW analytics.FactInventory
AS
SELECT store_id AS StoreKey, product_id AS ProductKey,
       quantity AS OnHandQuantity, CAST(1 AS int) AS StockRowCount
FROM production.stocks;
GO
-- Không có SnapshotDate: không gán ngày hiện tại hoặc ngày đơn hàng cho số tồn nguồn.
-- Không nối FactInventory trực tiếp với từng dòng FactSales rồi SUM số tồn.
