"""Build a standalone interactive BikeStores dashboard from the supplied SQL.

The HTML contains a local snapshot; it opens directly in a browser, requires
no web service or external CDN, and does not expose the database to a network.
Regenerate after changing the source SQL with: python scripts/build_dashboard_snapshot.py
"""
from __future__ import annotations

from datetime import datetime
import json
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
ANALYSIS = ROOT / "analysis"
DASHBOARD = ROOT / "dashboard"
sys.path.insert(0, str(ANALYSIS))
from analyze_bikestores import SOURCE, KEYS, ZERO, make_facts, parse_inserts, validate  # noqa: E402


def json_default(value):
    from decimal import Decimal
    if isinstance(value, Decimal):
        return str(value)
    raise TypeError(f"Cannot serialize {type(value).__name__}")


def main():
    tables, _ = parse_inserts(SOURCE.read_text(encoding="utf-8-sig"))
    validate(tables)
    facts = make_facts(tables)
    brands = {r["brand_id"]: r["brand_name"] for r in tables["production.brands"]}
    categories = {r["category_id"]: r["category_name"] for r in tables["production.categories"]}
    products = {r["product_id"]: r for r in tables["production.products"]}
    stores = {r["store_id"]: r for r in tables["sales.stores"]}
    status_names = {1: "Chờ xử lý", 2: "Đang xử lý", 3: "Bị từ chối", 4: "Hoàn tất"}

    sales = []
    for row in facts:
        product = products[row["product_id"]]
        sales.append({
            "order_id": row["order_id"], "item_id": row["item_id"],
            "order_date": datetime.strptime(row["order_date"], "%Y%m%d").strftime("%Y-%m-%d"),
            "year": row["year"], "month": row["month"],
            "status_key": row["order_status"], "status_name": status_names[row["order_status"]],
            "store_id": row["store_id"], "store_name": row["store_name"], "store_state": row["store_state"],
            "staff_id": row["staff_id"], "staff_name": row["staff_name"],
            "customer_id": row["customer_id"], "customer_state": row["customer_state"],
            "customer_city": row["customer_city"],
            "product_id": row["product_id"], "product_name": row["product_name"],
            "brand_name": row["brand_name"], "category_name": row["category_name"],
            "model_year": product["model_year"],
            "quantity": row["quantity"], "gross_amount": row["gross_amount"],
            "discount_amount": row["discount_amount"], "net_amount": row["net_amount"],
        })

    stock_lookup = {(r["store_id"], r["product_id"]): r["quantity"]
                    for r in tables["production.stocks"]}
    inventory = []
    for store_id, store in sorted(stores.items()):
        for product_id, product in sorted(products.items()):
            key = (store_id, product_id)
            inventory.append({
                "store_id": store_id, "store_name": store["store_name"],
                "product_id": product_id, "product_name": product["product_name"],
                "brand_name": brands[product["brand_id"]],
                "category_name": categories[product["category_id"]],
                "has_stock_row": key in stock_lookup,
                "on_hand_quantity": stock_lookup.get(key),
            })

    payload = {
        "generated_at": datetime.now().astimezone().strftime("%d/%m/%Y %H:%M"),
        "source": SOURCE.name,
        "row_counts": {table: len(rows) for table, rows in tables.items()},
        "sales": sales,
        "inventory": inventory,
    }
    template_path = DASHBOARD / "dashboard.template.html"
    output_path = DASHBOARD / "index.html"
    template = template_path.read_text(encoding="utf-8")
    data_json = json.dumps(payload, ensure_ascii=True, separators=(",", ":"), default=json_default)
    # Prevent literal </script> or HTML-sensitive characters in source data.
    data_json = data_json.replace("<", "\\u003c").replace(">", "\\u003e").replace("&", "\\u0026")
    marker = "__BIKESTORES_DATA_JSON__"
    assert template.count(marker) == 1, "Dashboard data marker must occur exactly once"
    output_path.write_text(template.replace(marker, data_json), encoding="utf-8")

    assert len(sales) == 4722
    assert len(inventory) == 963
    completed = [r for r in sales if r["status_key"] == 4]
    total = sum((r["net_amount"] for r in completed), ZERO)
    assert len({r["order_id"] for r in completed}) == 1445
    assert total == __import__("decimal").Decimal("6662615.2441")
    print(f"Created {output_path}")
    print(f"Embedded {len(sales):,} order lines and {len(inventory):,} store-product stock combinations.")
    print("Validated Completed orders = 1,445; Completed net sales = 6,662,615.2441.")


if __name__ == "__main__":
    main()
