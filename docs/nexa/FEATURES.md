# Nexa Inventory: InvenTree vs Nexa features

What InvenTree offers, what Nexa uses from it, and what Nexa added on top.

Sourcing: the "InvenTree offers" column is from general knowledge of InvenTree. The "We use" and
"We added" columns come from the plugin (`inventree-src/nexa_inventory_plugin/`), the Nexa UI
(`inventree-src/src/frontend/src/{pages,tables,components}/nexa/`) and `ROADMAP.md`. They were
read from the code, not verified by running the app.

| Feature | InvenTree offers | We use | We added |
|---|---|---|---|
| Products (parts, categories) | ✅ | ✅ | ✅ |
| Product catalogue fields (generic, strength, form, brand, MRP) | ❌ | – | ✅ |
| Rx and controlled flags | ❌ | – | ✅ |
| Bulk product import and safe bulk delete | Partial (generic import) | – | ✅ |
| Stock items, batch and expiry | ✅ | ✅ | – |
| Earliest-expiry-first selling | ❌ | – | ✅ |
| Stock adjustments and movements list | Partial (stock actions) | ✅ | ✅ |
| Stock locations and transfers (branches) | ✅ | ✅ | ✅ (branch filters) |
| Suppliers and customers (companies) | ✅ | ✅ | ✅ (DDA no., quick-add supplier) |
| Purchase orders | ✅ | Unconfirmed | ✅ (custom receive-stock flow) |
| Sales orders | ✅ | Unconfirmed | ✅ (custom sales and bills) |
| Sale types (cash, Rx, credit, return, write-off) | ❌ | – | ✅ |
| Customer returns | ✅ (return orders) | Unconfirmed | ✅ (custom flow) |
| Printable bills with PAN and DDA numbers | ❌ | – | ✅ |
| Nepali (Bikram Sambat) dates | ❌ | – | ✅ |
| Invoices, payments and receivables | ❌ | – | ✅ |
| Due-date notifications (scheduled) | ❌ (framework only) | ✅ (framework) | ✅ |
| Sales, receivables and expiry reports | ❌ | – | ✅ |
| Dashboard and Nexa pages | ❌ | – | ✅ |
| Plugin framework | ✅ | ✅ | ✅ (`nexa_inventory`) |
| REST API | ✅ | ✅ | ✅ (`/plugin/nexainventory/`) |
| Background worker and notifications | ✅ | ✅ | – |
| Permissions and settings | ✅ | ✅ | ✅ (pharmacy settings) |
| Translations (Lingui) | ✅ | ✅ | – |
| Manufacturing and build orders | ✅ | ❌ | – |
| Barcodes and labels | ✅ | Unconfirmed | – |
| Production Docker stack, backups, maintenance page | Partial (Docker docs) | – | ✅ |
| Insurance sales | ❌ | ❌ | Not built (open question) |
| Controlled-drug compliance register | ❌ | ❌ | Not built (out of scope for now) |

## Legend
- ✅ yes
- ❌ no
- – not applicable
- Unconfirmed: not checked whether the feature is still reachable in the UI

## Caveats
- Built-in purchase orders and sales orders: the roadmap planned to surface purchase orders (2e),
  but the code ships custom flows instead. Whether InvenTree's own PO and sales-order screens are
  still reachable in the UI has not been checked.
- Barcodes and labels are probably still in the base UI, but nothing in Nexa depends on them.
