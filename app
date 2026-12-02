"""Multi-Currency POS — run with:  streamlit run app.py"""
import io
import base64
from decimal import Decimal
import pandas as pd
import streamlit as st
import database as db
from analytics import page_dashboard
from billing import page_billing
from currency import CUR, DEFAULT_RATES, D, all_rates, fetch_live
from products import page_products
from receipt import receipt_panel

st.set_page_config("POS Billing", "🧾", layout="wide")
db.init()
with open(db.Path(__file__).with_name("styles.css"), encoding="utf-8") as f:
    st.markdown(f"<style>{f.read()}</style>", unsafe_allow_html=True)


def page_orders():
    st.title("🧾 Order history")
    rows = db.q("SELECT * FROM orders ORDER BY id DESC")
    if not rows:
        st.info("No orders yet.")
        return
    df = pd.DataFrame(rows)
    df["date"] = pd.to_datetime(df["created_at"]).dt.date
    c = st.columns(4)
    text = c[0].text_input("Search receipt / customer")
    d1 = c[1].date_input("From", df["date"].min())
    d2 = c[2].date_input("To", df["date"].max())
    pm = c[3].multiselect("Payment method", db.PAYMENTS)
    f = df[(df["date"] >= d1) & (df["date"] <= d2)]
    if pm:
        f = f[f["payment_method"].isin(pm)]
    if text:
        f = f[f["receipt_no"].str.contains(text, case=False) | f["customer"].fillna("").str.contains(text, case=False)]
    show = f[["receipt_no", "created_at", "customer", "total", "currency", "payment_method", "status"]]
    st.dataframe(show, hide_index=True)
    a, b = st.columns(2)
    a.download_button("⬇ Export CSV", show.to_csv(index=False).encode("utf-8-sig"), "orders.csv", "text/csv")
    import json
    items = pd.DataFrame([dict(receipt_no=r["receipt_no"], currency=r["currency"], **i)
                          for _, r in f.iterrows() for i in json.loads(r["items"])])
    buf = io.BytesIO()
    with pd.ExcelWriter(buf, engine="openpyxl") as xw:
        show.to_excel(xw, "Orders", index=False)
        items.to_excel(xw, "Items", index=False)
    b.download_button("⬇ Export Excel", buf.getvalue(), "orders.xlsx",
                      "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
    if f.empty:
        return
    sel = st.selectbox("Open receipt (view / reprint)", f["receipt_no"].tolist())
    o = db.get_order(sel)
    receipt_panel(o, "h")
    if o["status"] == "Paid":
        ok = st.checkbox("I confirm I want to void this order (stock will be restored)")
        if st.button("🚫 Void order", disabled=not ok):
            with db.conn() as cx:
                cx.execute("UPDATE orders SET status='Void' WHERE receipt_no=?", (sel,))
                for it in o["items"]:
                    if it["sku"] != "CUSTOM":
                        cx.execute("UPDATE products SET stock=stock+? WHERE sku=?", (it["qty"], it["sku"]))
            st.toast("Order voided", icon="🚫")
            st.rerun()


def page_settings():
    ss = st.session_state
    st.title("⚙️ Settings")
    S = db.settings()
    with st.form("shop"):
        a, b = st.columns(2)
        v = dict(
            shop_name=a.text_input("Shop name", S["shop_name"]), address=b.text_input("Address", S["address"]),
            phone=a.text_input("Phone", S["phone"]), email=b.text_input("Email", S["email"]),
            tax_id=a.text_input("Tax ID (optional)", S["tax_id"]), cashier=b.text_input("Default cashier", S["cashier"]),
            thanks=a.text_input("Thank-you message", S["thanks"]), prefix=b.text_input("Receipt prefix", S["prefix"]),
            default_currency=a.selectbox("Default currency", list(CUR), index=list(CUR).index(S["default_currency"])),
            tax_pct=str(b.number_input("Default tax %", 0.0, 100.0, float(D(S["tax_pct"])), 0.5)),
            service_pct=str(a.number_input("Default service charge %", 0.0, 100.0, float(D(S["service_pct"])), 0.5)))
        up = b.file_uploader("Shop logo (PNG/JPG)", type=["png", "jpg", "jpeg"])
        rm = st.checkbox("Remove current logo")
        if st.form_submit_button("💾 Save shop settings", type="primary"):
            v["logo"] = "" if rm else (base64.b64encode(up.getvalue()).decode() if up else S["logo"])
            v["prefix"] = "".join(ch for ch in v["prefix"] if ch.isalnum()) or "R"
            db.save_settings(v)
            st.toast("Settings saved", icon="✅")
            st.rerun()

    st.subheader("Exchange rates (units per 1 USD)")
    st.caption("Manual rates are used for conversion. Live rates come from open.er-api.com and need internet access; "
               "if the request fails your manual rates stay in use.")
    rv = ss.setdefault("rv", 0)
    if st.button("🌐 Fetch live rates"):
        try:
            db.save_settings({"rates": fetch_live()})
            ss.rv += 1
            st.success("Live rates saved.")
        except Exception as e:
            st.error(f"Could not fetch live rates ({e}). Manual rates remain in use.")
    r = all_rates(db.settings())
    ed = st.data_editor(pd.DataFrame({"currency": list(CUR), "per_1_USD": [float(D(r[c])) for c in CUR]}),
                        disabled=["currency"], hide_index=True, key=f"rates_{ss.rv}",
                        column_config={"per_1_USD": st.column_config.NumberColumn(min_value=0.000001, format="%.6f")})
    if st.button("💾 Save manual rates"):
        new = {row.currency: str(row.per_1_USD) for row in ed.itertuples()}
        new["USD"] = "1"
        if any(D(x) <= 0 for x in new.values()):
            st.error("Rates must be positive.")
        else:
            db.save_settings({"rates": new})
            ss.rv += 1
            st.toast("Rates saved", icon="✅")
            st.rerun()


PAGES = {"🛒 Billing": page_billing, "🧾 Orders": page_orders, "📦 Products": page_products,
         "📊 Dashboard": page_dashboard, "⚙️ Settings": page_settings}
st.sidebar.markdown("## 🧾 POS Billing")
PAGES[st.sidebar.radio("Menu", list(PAGES), label_visibility="collapsed")]()
