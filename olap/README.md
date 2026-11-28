# Phân tích BikeStores bằng SSAS trong Visual Studio

Quy trình của bài: **BikeStores → ETL bằng SQL → BikeStoresDW theo lược đồ sao → cube SSAS → phân tích bằng Browser hoặc MDX**. Solution [`BikeStoresOLAP.sln`](BikeStoresOLAP.sln) chứa project SSAS Multidimensional; các file Python và CSV không tham gia quy trình này.

## Công cụ và hai kết nối cần phân biệt

| Thành phần | Dùng để làm gì | Cấu hình trong bài |
| --- | --- | --- |
| SQL Server Database Engine | Chứa dữ liệu nguồn và kho dữ liệu | `.\SQLEXPRESS`, database `BikeStores` và `BikeStoresDW` |
| Visual Studio và Microsoft Analysis Services Projects | Thiết kế DSV, dimension, hierarchy, cube | Mở `BikeStoresOLAP.sln` |
| SSAS Multidimensional | Lưu và chạy cube sau triển khai | Deployment Server mặc định `localhost`; đổi theo instance SSAS thực tế |
| SSMS | Chạy SQL; kết nối Analysis Services để chạy MDX | Chọn đúng Server type cho từng tác vụ |

SQL Server Express có thể chứa hai database quan hệ nhưng không cung cấp máy chủ SSAS. Cài SQL Server Analysis Services từ bản Developer phù hợp cho học tập; chọn **Multidimensional and Data Mining Mode** và thêm tài khoản Windows của bạn vào danh sách quản trị viên SSAS. Nếu SSAS là named instance, Deployment Server có dạng `TENMAY\TENINSTANCE`, khác với instance Database Engine.

Trong Visual Studio, cài **Microsoft Analysis Services Projects** qua **Extensions → Manage Extensions** rồi khởi động lại Visual Studio. Nếu project hiện “incompatible” hoặc “application … was not found”, kiểm tra extension này trước. Microsoft hướng dẫn riêng [cài extension thiết kế](https://learn.microsoft.com/en-us/sql/ssdt/download-sql-server-data-tools-ssdt) và [cài máy chủ Analysis Services](https://learn.microsoft.com/en-us/analysis-services/instances/install-windows/install-analysis-services).

## Lược đồ sao vật lý

`BikeStoresDW` có một bảng fact trung tâm và sáu bảng dimension, với khóa chính/khóa ngoại thật. `Brand` và `Category` được gộp vào `DimProduct`, nên mỗi dimension nối trực tiếp vào fact.

```mermaid
erDiagram
    DimDate ||--o{ FactSales : OrderDateKey
    DimProduct ||--o{ FactSales : ProductKey
    DimStore ||--o{ FactSales : StoreKey
    DimStaff ||--o{ FactSales : StaffKey
    DimCustomer ||--o{ FactSales : CustomerKey
    DimOrderStatus ||--o{ FactSales : OrderStatusKey

    DimDate {
        int DateKey PK
        date FullDate
        int CalendarYear
        int YearQuarterKey
        int YearMonthKey
    }
    DimProduct {
        int ProductKey PK
        string ProductName
        int BrandKey
        string BrandName
        int CategoryKey
        string CategoryName
    }
    DimStore {
        int StoreKey PK
        string StoreName
        string StoreState
        string StoreCity
    }
    DimStaff {
        int StaffKey PK
        string StaffName
        int IsActive
    }
    DimCustomer {
        int CustomerKey PK
        string CustomerName
        string CustomerState
        string CustomerCity
    }
    DimOrderStatus {
        int OrderStatusKey PK
        string StatusName
    }
    FactSales {
        int OrderID PK
        int ItemID PK
        int OrderDateKey FK
        int ProductKey FK
        int StoreKey FK
        int StaffKey FK
        int CustomerKey FK
        int OrderStatusKey FK
        int Quantity
        decimal GrossAmount
        decimal DiscountAmount
        decimal NetAmount
    }
```

Một dòng `FactSales` tương ứng **một dòng chi tiết đơn hàng**, nhận diện bằng `(OrderID, ItemID)`. Giá bán lấy từ `sales.order_items.list_price`, không lấy giá niêm yết hiện tại trong bảng sản phẩm. `NetAmount = Quantity × UnitPrice × (1 − DiscountRate)`; tiền giữ bốn chữ số thập phân khi tính và làm tròn khi hiển thị.

Các dimension giữ khóa nguồn và phản ánh giá trị hiện có; bài không giả lập lịch sử thay đổi thuộc tính. Khách hàng chưa biết có `CustomerKey = -1`. Fact giữ mọi trạng thái đơn; doanh thu hoàn tất chỉ tính trạng thái `4`. Tồn kho không đưa vào cube bán hàng vì dữ liệu nguồn không có ngày quan sát tồn kho.

## Tạo và nạp kho dữ liệu

Nếu chưa có `BikeStores`, tạo database trong SSMS rồi chạy lần lượt [`01_create_objects.sql`](../database/01_create_objects.sql) và [`02_load_sample_data.sql`](../database/02_load_sample_data.sql) trong database đó. Không chạy lại hai file nạp nguồn trên database đã có dữ liệu.

Từ PowerShell tại thư mục gốc:

```powershell
& ".\scripts\Setup-BikeStores-StarSchema.ps1"
```

Hoặc chạy trực tiếp trong SSMS theo thứ tự:

1. [`05_create_star_schema.sql`](../database/05_create_star_schema.sql): tạo `BikeStoresDW`, sáu dimension và `FactSales`.
2. [`06_load_star_schema.sql`](../database/06_load_star_schema.sql): nạp lại các bảng kho dữ liệu từ `BikeStores` trong transaction.
3. [`07_validate_star_schema.sql`](../database/07_validate_star_schema.sql): kiểm tra số dòng, khóa và đối chiếu tiền với nguồn.

Quy trình này chỉ ghi vào kho dữ liệu chuyên dụng `BikeStoresDW`; không xuất CSV. Mỗi lần ETL thay đổi dữ liệu kho, cần Process lại cube để cập nhật dữ liệu MOLAP.

Để chỉ kiểm tra kho đã nạp, chạy `Setup-BikeStores-StarSchema.ps1 -ValidateOnly`. Script `scripts/Test-BikeStores-SsasProject.ps1` kiểm tra các file project đã lưu bằng thư viện AMO, mặc định lấy từ SSMS 22; nếu cài ở nơi khác, truyền `-AmoDirectory` đến thư mục chứa hai thư viện `Microsoft.AnalysisServices.Core.dll` và `Microsoft.AnalysisServices.dll`. Kiểm tra này không thực hiện Build hay Process trên SSAS.

## Mở và kiểm tra project

Mở [`BikeStoresOLAP.sln`](BikeStoresOLAP.sln). Trong Solution Explorer có Data Sources, Data Source Views, Dimensions và Cubes. Microsoft mô tả cấu trúc project tại [Create an Analysis Services Project](https://learn.microsoft.com/en-us/analysis-services/multidimensional-models/create-an-analysis-services-project-ssdt).

### Data Source

Mở Data Source và kiểm tra server `.\SQLEXPRESS`, database `BikeStoresDW`, xác thực Windows. Project dùng provider **MSOLEDBSQL**; máy chạy SSAS cũng cần provider này. Nếu máy chỉ có phiên bản provider khác, chọn provider đã cài trong hộp thoại kết nối và kiểm tra lại **Test Connection**.

**Impersonation Information** dùng tài khoản dịch vụ SSAS khi xử lý dữ liệu. Tài khoản này cần có login trên Database Engine và quyền đọc `BikeStoresDW`. Test Connection bằng tài khoản của bạn thành công chưa bảo đảm dịch vụ SSAS đọc được dữ liệu.

Xác định tên tài khoản trong **SQL Server Configuration Manager → SQL Server Services → SQL Server Analysis Services → Log On As**. Quản trị viên Database Engine cấp quyền đọc cho đúng tài khoản đó; không cấp `sysadmin` để xử lý lỗi đọc dữ liệu. Ví dụ cho tài khoản dịch vụ mặc định, chỉ thực hiện nếu tên thực tế đúng như ví dụ:

```sql
USE master;
CREATE LOGIN [NT SERVICE\MSSQLServerOLAPService] FROM WINDOWS;
GO
USE BikeStoresDW;
CREATE USER [NT SERVICE\MSSQLServerOLAPService]
    FOR LOGIN [NT SERVICE\MSSQLServerOLAPService];
ALTER ROLE db_datareader ADD MEMBER [NT SERVICE\MSSQLServerOLAPService];
```

Named instance có thể dùng tài khoản `NT SERVICE\MSOLAP$TENINSTANCE`; tài khoản tùy chỉnh sẽ có tên khác. Bỏ qua câu lệnh tạo login/user nếu đối tượng đã tồn tại. Xem [cấu hình impersonation của Data Source](https://learn.microsoft.com/en-us/analysis-services/multidimensional-models/set-impersonation-options-ssas-multidimensional).

### Data Source View

Mở DSV để xem `FactSales` nối với sáu dimension qua các khóa ngoại. Nếu đổi cấu trúc SQL, dùng **Refresh** trong DSV và kiểm tra lại column bindings trước khi Build. Bảy bảng này là dữ liệu đầu vào cube; DSV mô tả quan hệ, không phải một bước chuyển dữ liệu sang CSV.

### Dimensions và hierarchies

| Dimension | Hierarchy phân tích | Khóa cần chú ý |
| --- | --- | --- |
| Date | Calendar: Year → Quarter → Month → Date | Quarter dùng `YearQuarterKey`, Month dùng `YearMonthKey`, không dùng số quý/tháng riêng lẻ |
| Product | By Category: Category → Product; By Brand: Brand → Product | Product dùng `ProductKey`; tên sản phẩm chỉ là caption |
| Store | Geography: State → City → Store | City phân biệt bằng state và city |
| Staff | Staff, Active | Không suy ra cửa hàng giao dịch từ cửa hàng hiện tại của nhân viên |
| Customer | Geography: State → City → Customer | Có thành viên khách hàng chưa biết `-1` |
| Order Status | Status | Completed có khóa `4` |

Mở từng `.dim` để xem **Dimension Structure** và **Attribute Relationships**. Quan hệ thuộc tính của Calendar phải cho phép Date → Month → Quarter → Year. Category và Brand là hai nhánh độc lập, không ghép thành Brand → Category → Product.

### Cube và measures

Mở cube **BikeStores Sales**. Trong **Cube Structure**, nhóm bán hàng có `Gross Sales`, `Discount Amount`, `Net Sales`, `Units`, `Sales Lines`; các measure này giữ mọi trạng thái đơn. `Orders` ở nhóm riêng dùng **DistinctCount(OrderID)** để đếm đúng khi một đơn có nhiều sản phẩm.

Trong **Dimension Usage**, mỗi dimension nối tới mỗi measure group qua quan hệ **Regular** và khóa fact tương ứng. Trong **Calculations**, các measure `Completed Net Sales`, `Completed Units`, `Completed Orders` chọn trạng thái Completed. `Average Order Value` chia doanh thu hoàn tất cho số đơn hoàn tất; `Weighted Discount Rate` tính từ tổng chiết khấu và tổng giá trị trước chiết khấu của đơn hoàn tất. Định dạng hiển thị tiền không gán mã tiền tệ vì schema nguồn không khai báo đơn vị.

Khi đặt `Order Status` trên hàng hoặc bộ lọc để so sánh trạng thái, dùng các measure gốc `Net Sales`, `Units`, `Orders`. Các measure `Completed*` luôn cố định trạng thái `4`, nên có thể lặp tổng Completed nếu đưa từng trạng thái lên hàng.

Cube dùng MOLAP: SSAS lưu dữ liệu đã xử lý để truy vấn đa chiều. Các view `analytics.*` trong phần cũ vẫn là ví dụ ROLAP riêng.

## Build, Deploy, Process và Browse

1. Chuột phải project → **Properties → Deployment**. Đặt **Server** là instance SSAS Multidimensional thực tế và **Database** là `BikeStoresOLAP`. `localhost` chỉ đúng khi SSAS dùng default instance trên máy này.
2. Chọn **Build → Build Solution**. Nếu không nhận `.dwproj`, kiểm tra extension Analysis Services Projects.
3. Chuột phải project → **Deploy**. Dịch vụ SSAS phải đang chạy và tài khoản triển khai phải có quyền tạo database SSAS.
4. Chuột phải cube → **Process → Process Full → Run** nếu deployment chưa tự xử lý. Kiểm tra kết quả xử lý các dimension và partitions đều thành công.
5. Mở tab **Browser**, chọn **Reconnect** khi cần. Kéo `Completed Net Sales` vào vùng dữ liệu, `Date.Calendar` và `Store.Store` vào vùng phân tích. Mở rộng Year → Quarter → Month để drill-down; thu gọn để roll-up. Bộ lọc năm là slice; lọc đồng thời năm, cửa hàng và thương hiệu là dice.
6. Trong SSMS chọn Server type **Analysis Services**, kết nối cùng instance, chọn database `BikeStoresOLAP`, mở MDX Query và chạy từng câu ở [`01_sales_analysis.mdx`](queries/01_sales_analysis.mdx). MDX không chạy trong cửa sổ truy vấn Database Engine.

Nếu Deploy báo không kết nối được server, kiểm tra dịch vụ và đúng chế độ SSAS trước. Nếu Process báo login failed hoặc OLE DB error, kiểm tra provider và quyền đọc của tài khoản dịch vụ. Không thay server SSAS bằng `SQLEXPRESS` để khắc phục lỗi thiếu SSAS.

## Kết quả đối chiếu và nội dung nộp bài

Sau Process, truy vấn KPI đầu tiên phải khớp bộ mẫu:

| Chỉ tiêu | Giá trị |
| --- | ---: |
| Sales Lines mọi trạng thái | 4.722 |
| Orders mọi trạng thái | 1.615 |
| Sales Lines với Status = 4 | 4.214 |
| Completed Orders | 1.445 |
| Completed Units | 6.318 |
| Completed Net Sales hiển thị hai số lẻ | 6.662.615,24 |
| Average Order Value hiển thị hai số lẻ | 4.610,81 |

Đối soát SQL giữ đủ bốn số lẻ, còn cube hiển thị tiền với hai số lẻ. Số đơn distinct không cộng từ các nhóm sản phẩm con. Dữ liệu Completed năm 2018 chỉ đến 31/03/2018; truy vấn so sánh cùng kỳ dùng quý 1 thay vì so cả năm 2018 với cả năm 2017.

Để trình bày bài, lưu ảnh chụp DSV có bảy bảng và quan hệ sao; Date hierarchy và Attribute Relationships; Cube Structure và Dimension Usage; kết quả Process thành công; Browser drill-down; kết quả MDX slice, dice và pivot. Ảnh Process/Browser phải lấy sau khi chạy trên máy có SSAS. Bộ project và các câu truy vấn có sẵn không thay thế bằng chứng triển khai thực tế.
