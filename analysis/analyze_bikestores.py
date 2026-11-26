"""Reproduce BikeStores OLAP summaries from the supplied SQL INSERT data.

Python standard library only. Does not execute the source SQL, connect to SQL
Server, change the source files, or infer missing stock quantities/dates.
Money uses Decimal; source precision is retained until display rounding.
Run: python analysis/analyze_bikestores.py
"""

from __future__ import annotations

from collections import Counter, defaultdict
from datetime import datetime
from decimal import Decimal, ROUND_HALF_UP
import hashlib
import json
from pathlib import Path
import re
import sqlite3


ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "database" / "02_load_sample_data.sql"
OUTPUT = Path(__file__).resolve().parent
D = Decimal
ZERO = D("0")
STATUS = {1: "Pending", 2: "Processing", 3: "Rejected", 4: "Completed"}
KEYS = {
    "production.brands": ("brand_id",),
    "production.categories": ("category_id",),
    "production.products": ("product_id",),
    "sales.customers": ("customer_id",),
    "sales.stores": ("store_id",),
    "sales.staffs": ("staff_id",),
    "sales.orders": ("order_id",),
    "sales.order_items": ("order_id", "item_id"),
    "production.stocks": ("store_id", "product_id"),
}


def scalar(token: str):
    token = token.strip()
    if token.upper() == "NULL":
        return None
    if token.startswith("N'"):
        token = token[1:]
    if token.startswith("'") and token.endswith("'"):
        return token[1:-1].replace("''", "'")
    if re.fullmatch(r"[-+]?\d+", token):
        return int(token)
    if re.fullmatch(r"[-+]?\d+\.\d+", token):
        return D(token)
    raise ValueError(f"Unsupported SQL value: {token!r}")


def parse_inserts(source: str):
    header = re.compile(
        r"^\s*INSERT\s+INTO\s+([\w]+\.[\w]+)\s*\(([^)]+)\)\s*VALUES\s*",
        re.IGNORECASE | re.MULTILINE,
    )
    matches = list(header.finditer(source))
    assert len(matches) == len(re.findall(r"^\s*INSERT\s+INTO\b", source, re.I | re.M))
    tables = defaultdict(list)
    for match in matches:
        table = match[1].lower()
        assert table in KEYS, table
        columns = [x.strip().lower() for x in match[2].split(",")]
        position = match.end()
        while position < len(source) and source[position] == "(":
            position += 1
            start = position
            quoted = False
            tokens = []
            while position < len(source):
                char = source[position]
                if char == "'":
                    if quoted and position + 1 < len(source) and source[position + 1] == "'":
                        position += 2
                        continue
                    quoted = not quoted
                elif not quoted and char in ",)":
                    tokens.append(scalar(source[start:position]))
                    start = position + 1
                    if char == ")":
                        break
                position += 1
            assert not quoted and position < len(source), "Unterminated VALUES tuple"
            assert len(tokens) == len(columns), (table, columns, tokens)
            row = dict(zip(columns, tokens))
            # These two source tables omit IDENTITY(1,1) columns. Reproduce
            # their IDs for a clean database in the original INSERT order.
            implicit_key = {"sales.stores": "store_id", "sales.customers": "customer_id"}.get(table)
            if implicit_key and implicit_key not in row:
                row[implicit_key] = len(tables[table]) + 1
            tables[table].append(row)
            position += 1
            while position < len(source) and source[position].isspace():
                position += 1
            if position < len(source) and source[position] == ",":
                position += 1
                while position < len(source) and source[position].isspace():
                    position += 1
            else:
                break
    assert set(tables) == set(KEYS)
    return dict(tables), len(matches)


def validate(tables):
    for table, columns in KEYS.items():
        keys = [tuple(row[c] for c in columns) for row in tables[table]]
        assert len(keys) == len(set(keys)), f"Duplicate primary key: {table}"
    links = [
        ("production.products", "brand_id", "production.brands"),
        ("production.products", "category_id", "production.categories"),
        ("sales.staffs", "store_id", "sales.stores"),
        ("sales.staffs", "manager_id", "sales.staffs"),
        ("sales.orders", "customer_id", "sales.customers"),
        ("sales.orders", "store_id", "sales.stores"),
        ("sales.orders", "staff_id", "sales.staffs"),
        ("sales.order_items", "order_id", "sales.orders"),
        ("sales.order_items", "product_id", "production.products"),
        ("production.stocks", "product_id", "production.products"),
        ("production.stocks", "store_id", "sales.stores"),
    ]
    for child, key, parent in links:
        parent_key = KEYS[parent][0]
        allowed = {r[parent_key] for r in tables[parent]}
        assert all(r[key] is None or r[key] in allowed for r in tables[child]), (child, key)
    for row in tables["sales.order_items"]:
        assert row["quantity"] > 0 and row["list_price"] >= 0
        assert ZERO <= row["discount"] <= 1
    assert all(r["quantity"] is None or r["quantity"] >= 0 for r in tables["production.stocks"])
    assert all(r["order_status"] in STATUS for r in tables["sales.orders"])
    for row in tables["sales.orders"]:
        for field in ("order_date", "required_date", "shipped_date"):
            if row[field] is not None:
                datetime.strptime(row[field], "%Y%m%d")


def percentage(numerator, denominator):
    return D(numerator) / D(denominator) * 100 if denominator else None


def aggregate(rows, dimensions=()):
    groups = {}
    for row in rows:
        key = tuple(row[c] for c in dimensions)
        if key not in groups:
            groups[key] = {
                **dict(zip(dimensions, key)), "gross_amount": ZERO,
                "discount_amount": ZERO, "net_amount": ZERO,
                "quantity": 0, "line_count": 0,
                "_orders": set(), "_customers": set(),
            }
        group = groups[key]
        for metric in ("gross_amount", "discount_amount", "net_amount", "quantity"):
            group[metric] += row[metric]
        group["line_count"] += 1
        group["_orders"].add(row["order_id"])
        if row["customer_id"] is not None:
            group["_customers"].add(row["customer_id"])
    result = []
    for key in sorted(groups, key=lambda k: tuple(str(x) for x in k)):
        group = groups[key]
        group["order_count"] = len(group.pop("_orders"))
        group["customer_count"] = len(group.pop("_customers"))
        group["average_order_value"] = group["net_amount"] / group["order_count"]
        group["weighted_discount_pct"] = percentage(group["discount_amount"], group["gross_amount"])
        result.append(group)
    return result


def make_facts(tables):
    lookup = {table: {r[KEYS[table][0]]: r for r in rows}
              for table, rows in tables.items() if len(KEYS[table]) == 1}
    facts = []
    for item in tables["sales.order_items"]:
        order = lookup["sales.orders"][item["order_id"]]
        product = lookup["production.products"][item["product_id"]]
        store = lookup["sales.stores"][order["store_id"]]
        staff = lookup["sales.staffs"][order["staff_id"]]
        customer = lookup["sales.customers"].get(order["customer_id"], {})
        gross = item["quantity"] * item["list_price"]
        discount = gross * item["discount"]
        facts.append({
            "order_id": order["order_id"], "item_id": item["item_id"],
            "year": int(order["order_date"][:4]),
            "quarter": (int(order["order_date"][4:6]) - 1) // 3 + 1,
            "month": int(order["order_date"][4:6]),
            "year_month": order["order_date"][:4] + "-" + order["order_date"][4:6],
            "order_date": order["order_date"],
            "order_status": order["order_status"],
            "status_name": STATUS[order["order_status"]],
            "store_id": order["store_id"], "store_name": store["store_name"],
            "store_state": store["state"], "staff_id": staff["staff_id"],
            "staff_name": staff["first_name"] + " " + staff["last_name"],
            "customer_id": order["customer_id"],
            "customer_state": customer.get("state", "Unknown"),
            "customer_city": customer.get("city", "Unknown"),
            "product_id": product["product_id"], "product_name": product["product_name"],
            "model_year": product["model_year"],
            "brand_name": lookup["production.brands"][product["brand_id"]]["brand_name"],
            "category_name": lookup["production.categories"][product["category_id"]]["category_name"],
            "quantity": item["quantity"], "gross_amount": gross,
            "discount_amount": discount, "net_amount": gross - discount,
        })
    assert len(facts) == len(tables["sales.order_items"])
    assert {r["order_id"] for r in facts} == {r["order_id"] for r in tables["sales.orders"]}
    return facts


def independent_reconciliation(tables, facts, completed):
    """Reconcile Python Decimal aggregates against independent integer SQL."""
    connection = sqlite3.connect(":memory:")
    connection.executescript(
        "CREATE TABLE orders(order_id INTEGER PRIMARY KEY, status INTEGER);"
        "CREATE TABLE items(order_id INTEGER, item_id INTEGER, quantity INTEGER,"
        " price_cents INTEGER, discount_percent INTEGER, PRIMARY KEY(order_id,item_id));"
    )
    connection.executemany("INSERT INTO orders VALUES(?,?)", [
        (r["order_id"], r["order_status"]) for r in tables["sales.orders"]])
    connection.executemany("INSERT INTO items VALUES(?,?,?,?,?)", [
        (r["order_id"], r["item_id"], r["quantity"],
         int(r["list_price"] * 100), int(r["discount"] * 100))
        for r in tables["sales.order_items"]])
    checks = []
    for status, rows in ((None, facts), (4, completed)):
        where = "" if status is None else "WHERE o.status = 4"
        actual = connection.execute(
            "SELECT COUNT(*), COUNT(DISTINCT o.order_id), SUM(i.quantity), "
            "SUM(i.quantity*i.price_cents*(100-i.discount_percent)) "
            "FROM orders o JOIN items i ON i.order_id=o.order_id " + where).fetchone()
        expected = (len(rows), len({r["order_id"] for r in rows}),
                    sum(r["quantity"] for r in rows),
                    int(sum((r["net_amount"] for r in rows), ZERO) * 10000))
        assert actual == expected, (actual, expected)
        checks.append({"scope": "all_statuses" if status is None else "completed",
                       "join_row_count": actual[0], "distinct_orders": actual[1],
                       "quantity": actual[2], "net_amount_scale_10000": actual[3],
                       "result": "passed"})
    connection.close()
    for dims in (("year",), ("store_id",), ("brand_name",), ("category_name",),
                 ("store_id", "staff_id"), ("customer_state",), ("product_id",)):
        grouped = aggregate(completed, dims)
        assert sum((r["net_amount"] for r in grouped), ZERO) == sum(
            (r["net_amount"] for r in completed), ZERO), dims
    return checks


def stock_summary(tables):
    stocks = tables["production.stocks"]
    product_ids = {r["product_id"] for r in tables["production.products"]}
    result = []
    for store in tables["sales.stores"]:
        rows = [r for r in stocks if r["store_id"] == store["store_id"]]
        missing = sorted(product_ids - {r["product_id"] for r in rows})
        result.append({"store_id": store["store_id"], "store_name": store["store_name"],
                       "recorded_product_count": len(rows),
                       "recorded_quantity": sum(r["quantity"] for r in rows if r["quantity"] is not None),
                       "explicit_zero_count": sum(r["quantity"] == 0 for r in rows),
                       "null_quantity_count": sum(r["quantity"] is None for r in rows),
                       "missing_product_ids": missing})
    return result


def cube(rows, dimensions):
    """CUBE-equivalent grouping sets; each mask is a separate aggregation level."""
    result = []
    expected = sum((r["net_amount"] for r in rows), ZERO)
    for mask in range(1 << len(dimensions)):
        retained = tuple(name for bit, name in enumerate(reversed(dimensions))
                         if not mask & (1 << bit))
        retained = tuple(name for name in dimensions if name in retained)
        grouped = aggregate(rows, retained)
        assert sum((r["net_amount"] for r in grouped), ZERO) == expected
        for group in grouped:
            result.append({"grouping_level": mask,
                           **{name: group.get(name) for name in dimensions},
                           **group})
    return result


def json_default(value):
    if isinstance(value, Decimal):
        return format(value, "f")
    raise TypeError(type(value))


def display_money(value):
    value = D(value).quantize(D("0.01"), rounding=ROUND_HALF_UP)
    return f"{value:,.2f}".replace(",", "_").replace(".", ",").replace("_", ".")


def build_text(result):
    total = result["completed_kpi"][0]
    lines = [
        "PHAN TICH DA CHIEU OLAP BIKESTORES",
        "",
        "Phạm vi: dữ liệu mô phỏng trong hai file SQL được cung cấp.",
        "Tiền tệ: nguồn không khai báo mã tiền tệ; các giá trị dưới đây là đơn vị tiền theo nguồn.",
        "Quy ước: doanh thu phân tích là giá trị đơn Completed (status=4) sau chiết khấu.",
        "Không phải tiền đã thu hoặc lợi nhuận. Không bao gồm thuế/phí ngoài dữ liệu.",
        "Công thức: SUM(quantity * order_items.list_price * (1-discount)).",
        "Tính chính xác bằng Decimal; chỉ làm tròn 2 chữ số khi hiển thị.",
        "",
        "KẾT QUẢ TỔNG QUAN",
        f"Đơn hoàn tất: {total['order_count']}; dòng hàng: {total['line_count']}; số lượng: {total['quantity']}.",
        f"Giá trị trước giảm: {display_money(total['gross_amount'])}.",
        f"Chiết khấu: {display_money(total['discount_amount'])}.",
        f"Doanh thu sau giảm: {display_money(total['net_amount'])}.",
        f"Giá trị đơn trung bình: {display_money(total['average_order_value'])}.",
        f"Tỷ lệ chiết khấu có trọng số: {display_money(total['weighted_discount_pct'])}%.",
        "",
        "THEO NĂM ĐẶT HÀNG",
    ]
    for row in result["completed_by_year"]:
        lines.append(f"{row['year']}: {row['order_count']} đơn; doanh thu {display_money(row['net_amount'])}.")
    lines += ["2018 chỉ có đơn Completed trong quý I; không so cả năm với 2017.", "", "SO SÁNH CÙNG KỲ"]
    for row in result["period_comparisons"]:
        lines.append(f"{row['label']}: {display_money(row['net_growth_pct'])}% doanh thu; "
                     f"{display_money(row['order_growth_pct'])}% số đơn; {display_money(row['aov_growth_pct'])}% AOV.")
    for heading, key in (("THEO CỬA HÀNG", "completed_by_store"),
                         ("THEO THƯƠNG HIỆU", "completed_by_brand"),
                         ("THEO DANH MỤC", "completed_by_category")):
        lines += ["", heading]
        name_key = {"completed_by_store": "store_name", "completed_by_brand": "brand_name",
                    "completed_by_category": "category_name"}[key]
        for row in result[key]:
            lines.append(f"{row[name_key]}: {display_money(row['net_amount'])}; "
                         f"tỷ trọng {display_money(percentage(row['net_amount'], total['net_amount']))}%; "
                         f"{row['order_count']} đơn.")
    lines += ["", "TOP 5 SẢN PHẨM THEO DOANH THU"]
    for row in result["completed_top_products"][:5]:
        lines.append(f"{row['product_name']}: {display_money(row['net_amount'])}; số lượng {row['quantity']}.")
    lines += ["", "TỒN KHO GHI NHẬN KHÔNG CÓ NGÀY SNAPSHOT"]
    for row in result["inventory_by_store"]:
        lines.append(f"{row['store_name']}: tổng {row['recorded_quantity']}; "
                     f"{row['explicit_zero_count']} sản phẩm có dòng tồn bằng 0; "
                     f"{len(row['missing_product_ids'])} sản phẩm thiếu dòng tồn.")
    lines += ["", "MÔ HÌNH VÀ QUY TẮC OLAP",
              "FactSales: một dòng cho mỗi (order_id,item_id), giữ tất cả trạng thái.",
              "FactOrders: một dòng mỗi đơn; FactInventory: một dòng mỗi cặp cửa hàng-sản phẩm ghi nhận.",
              "Dimensions: Date, Product, Store, Staff, Customer, OrderStatus.",
              "Date: Year > Quarter > Month > Date. Product: Category > Product và Brand > Product.",
              "Giữ địa lý khách hàng riêng với địa lý cửa hàng. Không ghép Brand > Category thành cây.",
              "COUNT(DISTINCT order_id); AOV = tổng doanh thu / số đơn phân biệt.",
              "Tỷ lệ giảm = tổng giá trị chiết khấu / tổng giá trị trước giảm.",
              "Không cộng số đơn qua sản phẩm, không cộng AOV hoặc lấy trung bình các tỷ lệ đã tổng hợp.",
              "AOV sau khi lọc sản phẩm là doanh thu phần được lọc trên số đơn chứa phần đó, không phải toàn giỏ hàng.",
              "Tồn kho thiếu dòng không đồng nghĩa bằng 0; không cộng tồn kho qua thời gian.",
              "Không nối trực tiếp tồn kho với nhiều dòng bán hàng rồi SUM(quantity tồn).",
              "",
              "CÁC THAO TÁC OLAP ĐÃ CHUẨN BỊ",
              "Roll-up: cộng từ tháng lên quý, năm và toàn bộ.",
              "Drill-down: cửa hàng Baldwin năm 2017 xuống quý và tháng.",
              "Slice: cố định năm 2017 để xem cửa hàng và danh mục.",
              "Dice: quý I/2018, cửa hàng 1 hoặc 2, Trek hoặc Electra, Electric Bikes hoặc Mountain Bikes.",
              "Pivot: cửa hàng trên hàng, năm trên cột.",
              "Cube: Năm x Cửa hàng x Thương hiệu, 8 mức tổng hợp có grouping_level.",
              "Không cộng các dòng của nhiều grouping_level với nhau vì sẽ đếm lặp tổng.",
              "Drill-through: mở chi tiết đơn hàng của một ô tổng hợp.",
              "",
              "CÁCH CHẠY CÁC VIEW VÀ TRUY VẤN SQL SERVER",
              "Tạo và nạp BikeStores bằng hai file nguồn trong database sạch trước.",
              "Chạy database/03_olap_views.sql rồi database/04_olap_queries.sql trong SSMS.",
              "03 tạo schema analytics, 6 view chiều và 3 view fact; 04 chứa các SELECT phân tích.",
              "",
              "KIỂM CHỨNG",
              "Đã kiểm khóa chính, 11 liên kết khóa ngoại, miền giá trị và ngày tháng.",
              "Đã đối soát số dòng, số đơn, số lượng và tiền bằng SQL SQLite số nguyên độc lập.",
              "Đã đối soát tổng doanh thu qua các chiều năm, cửa hàng, thương hiệu, danh mục, nhân viên, địa lý, sản phẩm.",
              "SQL Server scripts là triển khai ROLAP bằng view và truy vấn, không phải cube SSAS đã triển khai.",
              "Bộ SQL triển khai ROLAP bằng view và truy vấn; kiểm tra kết nối dùng Windows Authentication trong PowerShell.",
              "Chạy lại phân tích: python analysis/analyze_bikestores.py",
              "Kết quả đầy đủ: analysis/ket_qua_olap.json (giữ độ chính xác tiền dưới dạng chuỗi).",
              "",
              "TÀI LIỆU KỸ THUẬT",
              "https://learn.microsoft.com/en-us/analysis-services/multidimensional-models/measures-and-measure-groups",
              "https://learn.microsoft.com/en-us/sql/t-sql/queries/select-group-by-transact-sql",
              "https://www.sqlservertutorial.net/getting-started/sql-server-sample-database/",
              ""]
    return "\n".join(lines)


def main():
    raw = SOURCE.read_bytes()
    tables, insert_count = parse_inserts(raw.decode("utf-8-sig"))
    validate(tables)
    facts = make_facts(tables)
    completed = [r for r in facts if r["order_status"] == 4]
    checks = independent_reconciliation(tables, facts, completed)
    yearly = aggregate(completed, ("year",))
    q1 = aggregate([r for r in completed if r["quarter"] == 1], ("year",))
    comparisons = []
    for label, rows, previous, current in (
        ("Năm 2017 so với 2016", yearly, 2016, 2017),
        ("Quý I/2018 so với quý I/2017", q1, 2017, 2018),
    ):
        previous_row = next(r for r in rows if r["year"] == previous)
        current_row = next(r for r in rows if r["year"] == current)
        comparisons.append({
            "label": label, "previous": previous_row, "current": current_row,
            "net_growth_pct": percentage(current_row["net_amount"] - previous_row["net_amount"], previous_row["net_amount"]),
            "order_growth_pct": percentage(current_row["order_count"] - previous_row["order_count"], previous_row["order_count"]),
            "aov_growth_pct": percentage(current_row["average_order_value"] - previous_row["average_order_value"], previous_row["average_order_value"]),
        })
    def ranked(dimensions):
        return sorted(aggregate(completed, dimensions), key=lambda r: (-r["net_amount"], str(r[dimensions[0]])))
    orders = tables["sales.orders"]
    result = {
        "source_file": SOURCE.name,
        "source_sha256": hashlib.sha256(raw).hexdigest(),
        "method": "Read-only parsing of supplied INSERT statements; Decimal and independent SQLite integer aggregates",
        "monetary_unit": "Unspecified in source schema; no currency conversion applied",
        "revenue_rule": "Order status 4; order_items prices; discount applied; order_date time axis",
        "source_insert_statements": insert_count,
        "source_row_counts": {k: len(v) for k, v in tables.items()},
        "coverage": {
            "first_order_date": min(r["order_date"] for r in orders),
            "last_order_date": max(r["order_date"] for r in orders),
            "last_completed_order_date": max(r["order_date"] for r in orders if r["order_status"] == 4),
            "last_shipped_date": max(r["shipped_date"] for r in orders if r["shipped_date"]),
        },
        "order_header_counts_by_month_status": [
            {"year_month": month[:4] + "-" + month[4:], "order_status": status,
             "status_name": STATUS[status], "order_count": count}
            for (month, status), count in sorted(Counter(
                (r["order_date"][:6], r["order_status"]) for r in orders).items())],
        "all_status_values": aggregate(facts, ("order_status", "status_name")),
        "completed_kpi": aggregate(completed),
        "completed_by_year": yearly,
        "completed_by_quarter": aggregate(completed, ("year", "quarter")),
        "completed_by_month": aggregate(completed, ("year_month",)),
        "period_comparisons": comparisons,
        "completed_by_store": ranked(("store_id", "store_name", "store_state")),
        "completed_by_year_store": aggregate(completed, ("year", "store_id", "store_name")),
        "completed_by_brand": ranked(("brand_name",)),
        "completed_by_category": ranked(("category_name",)),
        "completed_by_staff": ranked(("store_id", "store_name", "staff_id", "staff_name")),
        "completed_by_customer_state": ranked(("customer_state",)),
        "completed_top_products": ranked(("product_id", "product_name", "brand_name", "category_name"))[:10],
        "cube_year_store_brand": cube(completed, ("year", "store_id", "brand_name")),
        "slice_year_2017": aggregate([r for r in completed if r["year"] == 2017],
                                     ("store_name", "category_name")),
        "dice_q1_2018_selected_stores_brands_categories": aggregate([
            r for r in completed if r["year"] == 2018 and r["quarter"] == 1
            and r["store_id"] in (1, 2) and r["brand_name"] in ("Trek", "Electra")
            and r["category_name"] in ("Electric Bikes", "Mountain Bikes")],
            ("store_name", "brand_name", "category_name")),
        "inventory_by_store": stock_summary(tables),
        "quality": {
            "primary_key_checks": "passed for all 9 tables",
            "foreign_key_checks": "passed for all 11 links",
            "missing_customer_phone_count": sum(not r["phone"] for r in tables["sales.customers"]),
            "null_customer_order_count": sum(r["customer_id"] is None for r in orders),
            "null_shipped_date_count": sum(r["shipped_date"] is None for r in orders),
            "explicit_zero_stock_rows": sum(r["quantity"] == 0 for r in tables["production.stocks"]),
            "discount_values": sorted({r["discount"] for r in tables["sales.order_items"]}),
        },
        "reconciliation_checks": checks,
    }
    (OUTPUT / "ket_qua_olap.json").write_text(
        json.dumps(result, ensure_ascii=False, indent=2, default=json_default) + "\n", encoding="utf-8")
    summary = build_text(result)
    (OUTPUT / "ket_qua_olap.md").write_text(summary, encoding="utf-8-sig")
    print(json.dumps({"row_counts": result["source_row_counts"],
                      "completed_kpi": result["completed_kpi"],
                      "completed_by_year": yearly,
                      "period_comparisons": comparisons,
                      "reconciliation_checks": checks}, ensure_ascii=True, default=json_default, indent=2))


if __name__ == "__main__":
    main()
