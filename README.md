

Phân tích đa chiều cho cơ sở dữ liệu mẫu **BikeStores**: tạo **kho dữ liệu dạng lược đồ sao trong SQL Server**, sau đó xây dựng và phân tích **cube SSAS Multidimensional bằng Visual Studio**. Mở [`olap/BikeStoresOLAP.sln`](olap/BikeStoresOLAP.sln) và làm theo [hướng dẫn Visual Studio](olap/README.md).

Phần chính của bài dùng SQL, SSAS và MDX. Các view ROLAP, dashboard HTML, Python và file CSV là phần bổ trợ có sẵn, không bắt buộc cho quy trình SSAS.

## Cấu trúc thư mục

```text
database/
  01_create_objects.sql          # Tạo database objects và 2 schema
  02_load_sample_data.sql        # Nạp dữ liệu mẫu
  03_olap_views.sql              # Tạo schema analytics, dimension/fact views
  04_olap_queries.sql            # Các truy vấn roll-up, drill-down, slice, dice, cube...
  05_create_star_schema.sql      # Tạo BikeStoresDW và các bảng fact/dimension vật lý
  06_load_star_schema.sql        # ETL từ BikeStores sang BikeStoresDW
  07_validate_star_schema.sql    # Đối soát khóa, số dòng và doanh thu
olap/
  BikeStoresOLAP.sln             # Solution mở bằng Visual Studio
  BikeStoresOLAP/                # Project SSAS, Data Source, DSV, dimensions và cube
  queries/01_sales_analysis.mdx  # Các truy vấn phân tích cube
  README.md                     # Hướng dẫn dựng, triển khai, process và browse cube
scripts/
  Setup-BikeStores-StarSchema.ps1 # Tạo, nạp và kiểm tra kho dữ liệu; không xuất CSV
  Setup-And-Run-BikeStores-Olap.ps1
  Refresh-BikeStores-Dashboard.ps1
  Test-SqlConnection.ps1
  build_dashboard_snapshot.py
analysis/
  analyze_bikestores.py          # Đối soát và phân tích độc lập từ INSERT statements
  ket_qua_olap.json
  ket_qua_olap.md
dashboard/
  dashboard.template.html        # Template giao diện
  index.html                     # Snapshot có sẵn để mở trên trình duyệt
results/                          # CSV truy vấn được tạo lại khi chạy setup
Tai_lieu_tra_loi_van_dap_BikeStores.docx  # Câu trả lời ôn vấn đáp theo 10 giai đoạn
```

## Yêu cầu

- Windows và SQL Server Database Engine để chứa `BikeStores` và `BikeStoresDW`; có thể dùng instance `.\SQLEXPRESS` hiện tại.
- Visual Studio với extension **Microsoft Analysis Services Projects** để mở project SSAS.
- SQL Server Analysis Services **Multidimensional** để triển khai và chạy cube. SQL Server Express chỉ dùng cho dữ liệu quan hệ; cần cài thêm SSAS từ bản Developer phù hợp cho học tập.
- SQL Server Management Studio (SSMS) để chạy SQL và các truy vấn MDX.
- Windows PowerShell 5.1 trở lên.
- Python 3.10 trở lên chỉ cần khi sử dụng phần phân tích hoặc tạo dashboard bổ trợ.

Visual Studio và extension thiết kế cube là hai thành phần riêng. Xem [cài SSDT và extension Analysis Services](https://learn.microsoft.com/en-us/sql/ssdt/download-sql-server-data-tools-ssdt) và [cài SSAS ở chế độ Multidimensional](https://learn.microsoft.com/en-us/analysis-services/instances/install-windows/install-analysis-services).

## Chạy bài SQL và SSAS

1. Nếu chưa có dữ liệu nguồn `BikeStores`, tạo database này trong SSMS, chọn nó rồi chạy `database/01_create_objects.sql` và `database/02_load_sample_data.sql` một lần. Nếu đã có dữ liệu mẫu thì dùng lại.
2. Chạy script sau từ thư mục gốc để tạo, nạp và kiểm tra **BikeStoresDW**:

   ```powershell
   & ".\scripts\Setup-BikeStores-StarSchema.ps1"
   ```

   Hoặc chạy lần lượt `05_create_star_schema.sql`, `06_load_star_schema.sql`, `07_validate_star_schema.sql` trong SSMS. Script ETL nạp lại các bảng kho dữ liệu chuyên dụng, không sửa các bảng giao dịch nguồn.
3. Mở [`olap/BikeStoresOLAP.sln`](olap/BikeStoresOLAP.sln) trong Visual Studio. Kiểm tra Data Source trỏ tới `.\SQLEXPRESS`, database `BikeStoresDW`.
4. Đặt **Deployment → Server** là instance **Analysis Services Multidimensional** đã cài, rồi Build, Deploy và Process cube.
5. Mở tab **Browser** của cube `BikeStores Sales`; kéo thả measures/dimensions hoặc chạy [các truy vấn MDX](olap/queries/01_sales_analysis.mdx) trong SSMS kết nối Analysis Services.

Hướng dẫn chi tiết, sơ đồ sao và kết quả đối chiếu ở [`olap/README.md`](olap/README.md). Bước tạo kho dữ liệu không dùng Python và không xuất CSV.

## Chạy phần ROLAP và xuất CSV bổ trợ

Mở PowerShell tại thư mục gốc của repository:

```powershell
cd C:\duong-dan\toi\BikeStores-OLAP
& ".\scripts\Test-SqlConnection.ps1"
& ".\scripts\Setup-And-Run-BikeStores-Olap.ps1"
```

Script setup sẽ tự tạo database `BikeStores` nếu chưa có, chạy lần lượt file tạo objects, nạp dữ liệu, triển khai view OLAP và xuất các kết quả truy vấn vào thư mục `results/results_<timestamp>/`. Nếu database đã có dữ liệu đúng bộ mẫu, script giữ nguyên và chỉ kiểm tra/tái sử dụng; script không `DROP DATABASE` và không xoá các dòng hiện có.

Nếu chạy thủ công trong SSMS, dùng database sạch và chạy theo thứ tự:

1. `database/01_create_objects.sql`
2. `database/02_load_sample_data.sql`
3. `database/03_olap_views.sql`
4. `database/04_olap_queries.sql`

## Dashboard

Để xem snapshot đã chuẩn bị, mở [`dashboard/index.html`](dashboard/index.html) bằng Edge hoặc Chrome. File chạy offline, không cần web server và không kết nối trực tiếp tới SQL Server.

Sau khi dữ liệu trong SQL Server thay đổi, tạo snapshot mới bằng PowerShell:

```powershell
& ".\scripts\Refresh-BikeStores-Dashboard.ps1"
```

Hoặc dựng snapshot từ file SQL mà không cần kết nối SQL Server:

```powershell
python .\scripts\build_dashboard_snapshot.py
```

## Phân tích độc lập

```powershell
python .\analysis\analyze_bikestores.py
```

Kết quả được ghi vào [`analysis/ket_qua_olap.json`](analysis/ket_qua_olap.json) và [`analysis/ket_qua_olap.md`](analysis/ket_qua_olap.md). Chương trình đọc các câu `INSERT` trong `database/02_load_sample_data.sql`, dùng `Decimal`, kiểm tra khóa/liên kết và đối soát thêm bằng số nguyên SQLite; chương trình không sửa file SQL và không kết nối database.

## Mô hình và quy ước số liệu

- `FactSales` có grain `(OrderID, ItemID)` và giữ mọi trạng thái đơn; doanh thu báo cáo chỉ dùng `OrderStatusKey = 4` (Completed).
- Doanh thu sau chiết khấu là `quantity × list_price × (1 - discount)`, theo `order_date`. Schema nguồn không khai báo mã tiền tệ.
- Các chiều chính: Date, Product, Store, Staff, Customer và OrderStatus. Cây sản phẩm có Category → Product và Brand → Product; Brand và Category là hai nhánh song song.
- `COUNT(DISTINCT OrderID)` và AOV phải tính lại ở đúng mức tổng hợp, không cộng số đơn qua các nhóm giao nhau.
- Đơn Completed năm 2018 trong bộ mẫu chỉ có dữ liệu đến ngày 31/03/2018, nên không so sánh cả năm 2018 với cả năm 2017.
- Bảng tồn kho không có ngày snapshot; dòng sản phẩm bị thiếu không được tự động xem là tồn bằng 0 và không cộng tồn kho qua thời gian.

## Số liệu kiểm tra của bộ mẫu

| Chỉ tiêu | Giá trị |
| --- | ---: |
| Đơn Completed | 1.445 |
| Dòng hàng Completed | 4.214 |
| Số lượng sản phẩm bán | 6.318 |
| Doanh thu sau chiết khấu | 6.662.615,24 |
| Giá trị đơn trung bình | 4.610,81 |

Nguồn dữ liệu: [BikeStores Sample Database – SQL Server Tutorial](https://www.sqlservertutorial.net/getting-started/sql-server-sample-database/). Các file SQL gốc được giữ trong `database/` và cần được chạy theo đúng thứ tự ở trên.

## Đưa lên GitHub

Tại thư mục gốc:

```powershell
git init
git add .
git commit -m "Add BikeStores OLAP dashboard"
git branch -M main
git remote add origin https://github.com/<tai-khoan>/<repository>.git
git push -u origin main
```

Các file CSV xuất trong `results/results_<timestamp>/`, cache Python và file database cục bộ đã được loại khỏi commit qua [`.gitignore`](.gitignore). Snapshot `dashboard/index.html`, template, SQL, script và kết quả JSON/Markdown vẫn được giữ để người xem repository có thể kiểm tra và mở dashboard ngay.
