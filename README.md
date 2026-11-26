# BikeStores OLAP Dashboard

Phân tích đa chiều (OLAP/ROLAP) cho cơ sở dữ liệu mẫu **BikeStores**. Dự án dùng SQL Server để tạo dữ liệu và các view phân tích, Python để kiểm tra độc lập và tạo snapshot, cùng một dashboard HTML có thể mở trực tiếp trên trình duyệt.

## Cấu trúc thư mục

```text
database/
  01_create_objects.sql          # Tạo database objects và 2 schema
  02_load_sample_data.sql        # Nạp dữ liệu mẫu
  03_olap_views.sql              # Tạo schema analytics, dimension/fact views
  04_olap_queries.sql            # Các truy vấn roll-up, drill-down, slice, dice, cube...
scripts/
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
```

## Yêu cầu

- Windows và SQL Server Express với instance `SQLEXPRESS` đang chạy.
- SQL Server Management Studio (SSMS) nếu muốn chạy từng file SQL bằng tay.
- Windows PowerShell 5.1 trở lên.
- Python 3.10 trở lên; phần phân tích chỉ dùng thư viện chuẩn, không cần `pip install`.

## Chạy nhanh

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
