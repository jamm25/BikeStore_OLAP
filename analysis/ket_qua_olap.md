PHAN TICH DA CHIEU OLAP BIKESTORES

Phạm vi: dữ liệu mô phỏng trong hai file SQL được cung cấp.
Tiền tệ: nguồn không khai báo mã tiền tệ; các giá trị dưới đây là đơn vị tiền theo nguồn.
Quy ước: doanh thu phân tích là giá trị đơn Completed (status=4) sau chiết khấu.
Không phải tiền đã thu hoặc lợi nhuận. Không bao gồm thuế/phí ngoài dữ liệu.
Công thức: SUM(quantity * order_items.list_price * (1-discount)).
Tính chính xác bằng Decimal; chỉ làm tròn 2 chữ số khi hiển thị.

KẾT QUẢ TỔNG QUAN
Đơn hoàn tất: 1445; dòng hàng: 4214; số lượng: 6318.
Giá trị trước giảm: 7.438.010,06.
Chiết khấu: 775.394,82.
Doanh thu sau giảm: 6.662.615,24.
Giá trị đơn trung bình: 4.610,81.
Tỷ lệ chiết khấu có trọng số: 10,42%.

THEO NĂM ĐẶT HÀNG
2016: 620 đơn; doanh thu 2.372.849,20.
2017: 671 đơn; doanh thu 3.346.972,65.
2018: 154 đơn; doanh thu 942.793,40.
2018 chỉ có đơn Completed trong quý I; không so cả năm với 2017.

SO SÁNH CÙNG KỲ
Năm 2017 so với 2016: 41,05% doanh thu; 8,23% số đơn; 30,33% AOV.
Quý I/2018 so với quý I/2017: 7,66% doanh thu; -9,41% số đơn; 18,84% AOV.

THEO CỬA HÀNG
Baldwin Bikes: 4.701.209,57; tỷ trọng 70,56%; 1019 đơn.
Santa Cruz Bikes: 1.255.491,65; tỷ trọng 18,84%; 284 đơn.
Rowlett Bikes: 705.914,03; tỷ trọng 10,60%; 142 đơn.

THEO THƯƠNG HIỆU
Trek: 3.919.362,61; tỷ trọng 58,83%; 766 đơn.
Electra: 1.019.610,57; tỷ trọng 15,30%; 980 đơn.
Surly: 868.807,25; tỷ trọng 13,04%; 490 đơn.
Sun Bicycles: 310.418,23; tỷ trọng 4,66%; 355 đơn.
Haro: 163.783,26; tỷ trọng 2,46%; 175 đơn.
Heller: 157.219,74; tỷ trọng 2,36%; 91 đơn.
Pure Cycles: 143.213,55; tỷ trọng 2,15%; 221 đơn.
Ritchey: 78.186,46; tỷ trọng 1,17%; 76 đơn.
Strider: 2.013,59; tỷ trọng 0,03%; 9 đơn.

THEO DANH MỤC
Mountain Bikes: 2.486.420,26; tỷ trọng 37,32%; 788 đơn.
Road Bikes: 1.327.155,64; tỷ trọng 19,92%; 251 đơn.
Cruisers Bicycles: 866.524,40; tỷ trọng 13,01%; 865 đơn.
Electric Bikes: 733.493,75; tỷ trọng 11,01%; 164 đơn.
Cyclocross Bicycles: 642.584,83; tỷ trọng 9,64%; 228 đơn.
Comfort Bicycles: 346.450,00; tỷ trọng 5,20%; 425 đơn.
Children Bicycles: 259.986,37; tỷ trọng 3,90%; 563 đơn.

TOP 5 SẢN PHẨM THEO DOANH THU
Trek Slash 8 27.5 - 2016: 544.318,64; số lượng 151.
Trek Conduit+ - 2016: 381.148,73; số lượng 142.
Trek Fuel EX 8 29 - 2016: 354.813,78; số lượng 138.
Surly Straggler 650b - 2016: 220.713,99; số lượng 147.
Trek Remedy 29 Carbon Frameset - 2016: 199.996,89; số lượng 123.

TỒN KHO GHI NHẬN KHÔNG CÓ NGÀY SNAPSHOT
Santa Cruz Bikes: tổng 4532; 10 sản phẩm có dòng tồn bằng 0; 8 sản phẩm thiếu dòng tồn.
Baldwin Bikes: tổng 4359; 10 sản phẩm có dòng tồn bằng 0; 8 sản phẩm thiếu dòng tồn.
Rowlett Bikes: tổng 4620; 5 sản phẩm có dòng tồn bằng 0; 8 sản phẩm thiếu dòng tồn.

MÔ HÌNH VÀ QUY TẮC OLAP
FactSales: một dòng cho mỗi (order_id,item_id), giữ tất cả trạng thái.
FactOrders: một dòng mỗi đơn; FactInventory: một dòng mỗi cặp cửa hàng-sản phẩm ghi nhận.
Dimensions: Date, Product, Store, Staff, Customer, OrderStatus.
Date: Year > Quarter > Month > Date. Product: Category > Product và Brand > Product.
Giữ địa lý khách hàng riêng với địa lý cửa hàng. Không ghép Brand > Category thành cây.
COUNT(DISTINCT order_id); AOV = tổng doanh thu / số đơn phân biệt.
Tỷ lệ giảm = tổng giá trị chiết khấu / tổng giá trị trước giảm.
Không cộng số đơn qua sản phẩm, không cộng AOV hoặc lấy trung bình các tỷ lệ đã tổng hợp.
AOV sau khi lọc sản phẩm là doanh thu phần được lọc trên số đơn chứa phần đó, không phải toàn giỏ hàng.
Tồn kho thiếu dòng không đồng nghĩa bằng 0; không cộng tồn kho qua thời gian.
Không nối trực tiếp tồn kho với nhiều dòng bán hàng rồi SUM(quantity tồn).

CÁC THAO TÁC OLAP ĐÃ CHUẨN BỊ
Roll-up: cộng từ tháng lên quý, năm và toàn bộ.
Drill-down: cửa hàng Baldwin năm 2017 xuống quý và tháng.
Slice: cố định năm 2017 để xem cửa hàng và danh mục.
Dice: quý I/2018, cửa hàng 1 hoặc 2, Trek hoặc Electra, Electric Bikes hoặc Mountain Bikes.
Pivot: cửa hàng trên hàng, năm trên cột.
Cube: Năm x Cửa hàng x Thương hiệu, 8 mức tổng hợp có grouping_level.
Không cộng các dòng của nhiều grouping_level với nhau vì sẽ đếm lặp tổng.
Drill-through: mở chi tiết đơn hàng của một ô tổng hợp.

CÁCH CHẠY CÁC VIEW VÀ TRUY VẤN SQL SERVER
Tạo và nạp BikeStores bằng hai file nguồn trong database sạch trước.
Chạy database/03_olap_views.sql rồi database/04_olap_queries.sql trong SSMS.
03 tạo schema analytics, 6 view chiều và 3 view fact; 04 chứa các SELECT phân tích.

KIỂM CHỨNG
Đã kiểm khóa chính, 11 liên kết khóa ngoại, miền giá trị và ngày tháng.
Đã đối soát số dòng, số đơn, số lượng và tiền bằng SQL SQLite số nguyên độc lập.
Đã đối soát tổng doanh thu qua các chiều năm, cửa hàng, thương hiệu, danh mục, nhân viên, địa lý, sản phẩm.
SQL Server scripts là triển khai ROLAP bằng view và truy vấn, không phải cube SSAS đã triển khai.
Bộ SQL triển khai ROLAP bằng view và truy vấn; kiểm tra kết nối dùng Windows Authentication trong PowerShell.
Chạy lại phân tích: python analysis/analyze_bikestores.py
Kết quả đầy đủ: analysis/ket_qua_olap.json (giữ độ chính xác tiền dưới dạng chuỗi).

TÀI LIỆU KỸ THUẬT
https://learn.microsoft.com/en-us/analysis-services/multidimensional-models/measures-and-measure-groups
https://learn.microsoft.com/en-us/sql/t-sql/queries/select-group-by-transact-sql
https://www.sqlservertutorial.net/getting-started/sql-server-sample-database/
