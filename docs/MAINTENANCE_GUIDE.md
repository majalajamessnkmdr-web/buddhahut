# Buddha Hut – Maintenance Guide (for the developer)

How the site is built, how to change it safely, and how to move it to a new computer, a new Supabase project or a new Razorpay account.

> Never put a **password**, the **Razorpay Key Secret**, the **webhook secret** or the Supabase **service_role** key in any file of this repository. The GitHub repository is **public**, so anyone can read everything in it.

---

## 1. How it fits together

```
Customer phone ──► buddhahut.in (GitHub Pages: plain HTML files from this repo)
                        │
                        ├──► Supabase (database, logins, live updates)
                        │        └── Edge Function "clever-action" ──► Razorpay (online payment)
                        └──► Razorpay checkout window (payment)
Razorpay ──webhook──► Edge Function "clever-action" (marks the order Paid)
```

| Part | Where | What it does |
|---|---|---|
| Website hosting | GitHub Pages, repo `majalajamessnkmdr-web/buddhahut`, branch `main` | Serves the files. **Pushing to `main` = the live site changes in 1–2 minutes.** |
| Domain | `CNAME` file → `buddhahut.in` | Custom domain for GitHub Pages |
| Database + logins | Supabase project `oujnbjwrjqodmpbunjaw` | Menu, orders, news, quotes, admin/staff login |
| Payments | Razorpay, through the Supabase Edge Function | Creates payment orders and confirms payments |

There is **no build step**: you edit the HTML files and push.

## 2. Files in this repository

| File / folder | What it is |
|---|---|
| `index.html` | Public website **and** the whole admin panel (opened with `?admin` / `?kitchen`) |
| `order.html` | Customer ordering page (QR orders, cart, payment, order tracking, "Your bill today") |
| `admin.html` | Redirects to `index.html?admin` |
| `kitchen.html` | Redirects to `index.html?kitchen` (staff login: Prep List and today's Orders, with Mark Paid) |
| `contact.html`, `terms.html`, `privacy.html`, `refund-policy.html`, `shipping-policy.html` | Policy pages that Razorpay needs. Style: `css/policy.css` |
| `images/` | Photos and logos |
| `js/qrcode-generator.js` | Makes the shop QR code in Admin → QR Code |
| `supabase/*.sql` | Database scripts (see section 5) |
| `supabase/functions/razorpay/index.ts` | Payment Edge Function code |
| `docs/ADMIN_GUIDE.md`, `docs/CUSTOMER_GUIDE.md` | Easy guides for the owner, staff and customers |
| `docs/MAINTENANCE_GUIDE.md` | This file |

Settings that are written inside the code:

| Setting | File and line to look for | Notes |
|---|---|---|
| Supabase address and public key | `SUPABASE_URL`, `SUPABASE_ANON_KEY` in `index.html` **and** `order.html` | The publishable (anon) key is meant to be public |
| Admin login email | `ADMIN_EMAIL` in `index.html` **and** `is_admin()` in `supabase/staff_role.sql` | Must be the same in both places |
| Staff login email | `STAFF_EMAIL` in `index.html` **and** `supabase/staff_password.sql` | Must be the same in both places |
| Payment function name | `PAYMENT_FUNCTION = 'clever-action'` in `order.html` | The URL name of the Edge Function |
| Online payment on/off | `ONLINE_PAY_LIVE` in `order.html` | `false` hides "Pay online now" (except with `?testpay=1`) |
| WhatsApp number | `WHATSAPP_NUMBER` in `order.html` | |
| Contact email on pages | `index.html` footer and the 5 policy pages | |

## 3. Set up a computer (first time, or a new computer)

1. Install **Git** (https://git-scm.com), **VS Code** (https://code.visualstudio.com) and **Python 3** (https://python.org, tick "Add to PATH").
2. Get the code:
   ```bash
   git clone https://github.com/majalajamessnkmdr-web/buddhahut.git
   cd buddhahut
   git config user.name  "your name"
   git config user.email "your-email@example.com"
   ```
3. The first `git push` opens a GitHub sign-in window. Sign in with the GitHub account that owns the repository (or one that was added as a collaborator in GitHub → repo → Settings → Collaborators).

## 4. Change the code (every time)

1. **Get the latest code first:** `git pull`
2. **Edit** the files in VS Code.
3. **Test on your computer:**
   ```bash
   python -m http.server 8080
   ```
   Open http://localhost:8080 (website), http://localhost:8080/order.html (ordering), http://localhost:8080/admin.html (admin), http://localhost:8080/kitchen.html (kitchen).
   - The local site uses the **real** Supabase database. Orders you place while testing are real orders: mark them Completed or Cancelled in Admin afterwards.
   - Press **Ctrl + F5** after each change so the browser does not show the old page. (Or press F12 → Network → tick **Disable cache**.)
   - Press **F12 → Console** to see errors.
   - Phone test on the same Wi-Fi: find the computer's IP with `ipconfig` and open `http://<that IP>:8080` on the phone.
   - Stop the server with **Ctrl + C**.
4. **Publish:**
   ```bash
   git status                 # see what changed
   git add -A                 # or name the files: git add index.html order.html
   git commit -m "Short description of the change"
   git push
   ```
5. **Check the live site** after 1–2 minutes: https://buddhahut.in (Ctrl + F5). Progress is shown in GitHub → repo → **Actions** ("pages build and deployment").
6. **Phones keep old copies.** Tell users to close and reopen the page if they still see the old version.

### Undo a bad change
```bash
git log --oneline          # find the commit that broke things
git revert <commit-id>     # makes a new commit that undoes it
git push
```
`git revert` is safe. Do not use `git reset --hard` or `git push --force` on `main`: they can delete work and the live site.

### Bigger changes (optional)
Work on a branch so the live site is not touched until you are ready:
```bash
git checkout -b my-change
# edit, commit ...
git push -u origin my-change
# when happy: open a Pull Request on GitHub and merge it into main
```

## 5. Supabase (database and logins)

Dashboard: https://supabase.com/dashboard → project **BudhaHut**.

### 5.1 How to run an SQL file
Supabase → **SQL Editor** → **New query** → open the `.sql` file in VS Code, copy **everything**, paste → **Run**. "Success. No rows returned" is good.

### 5.2 The SQL files, in order

| # | File | What it does | Status on the live project |
|---|---|---|---|
| 1 | `schema.sql` | Creates the tables (items, orders, news, quotes, …) | Done. **Do not run again** on the live project |
| 2 | `takeaway_ordering.sql` | Ordering functions (place order, track order, switch to counter) | Done |
| 3 | `staff_role.sql` | Admin vs staff access rules, `is_admin()`, Prep List data for staff | Done |
| 4 | `prep_functions.sql` | Prep List buttons − + ✓ and All Done | Done |
| 5 | `realtime_orders.sql` | New orders show in Admin instantly (without it: every 10 seconds) | Run if not done yet |
| 6 | `customer_bill.sql` | "Your bill today" on the order page | Done |
| 7 | `staff_password.sql` | Admin can change the staff password in Admin → Password | Done |
| 8 | `staff_orders.sql` | Kitchen login can see today's orders, move their status and mark them paid (not cancel) | **Run it again** after every change to it |

Rules:
- All files except `schema.sql` are safe to run again.
- **If you run `schema.sql` or `takeaway_ordering.sql` again, run `staff_role.sql` again afterwards.** They reset the order access rules, and without `staff_role.sql` the staff login could see customer details.
- When you change the database, put the change in a `.sql` file in `supabase/` and commit it, so the repo always matches the database.
- Supabase gives new functions to the public (`anon`) by default. In every new function file, add `revoke all on function ... from public, anon;` and grant only what is needed (see `prep_functions.sql`).

### 5.3 Logins (Authentication → Users)

| Login | Email | Password |
|---|---|---|
| Admin | `watermoon4477@gmail.com` | Owner knows it. Change it in Admin → Password |
| Staff | `staff@buddhahut.in` | Change it in Admin → Password → Kitchen Staff Password |

- **Forgot the admin password:** Supabase → Authentication → Users → the admin user → ⋯ → **Send password recovery**, or set a new password there.
- **Change the admin email:** change it in Supabase → Authentication → Users, then `ADMIN_EMAIL` in `index.html` and the email in `is_admin()` in `staff_role.sql`; run `staff_role.sql`; push.
- **Change the staff email:** the same idea with `STAFF_EMAIL` in `index.html` and `staff_password.sql`.

### 5.4 Edge Function (payments)

- Code: `supabase/functions/razorpay/index.ts`. In Supabase it is shown as **razorpay**, but its URL name is **`clever-action`**:
  `https://oujnbjwrjqodmpbunjaw.supabase.co/functions/v1/clever-action`
- **Update it after changing `index.ts`:** Supabase → Edge Functions → razorpay → **Code** → paste the whole new `index.ts` → **Deploy**. (Pushing to GitHub does **not** update the function.)
  Or with the Supabase CLI: `supabase functions deploy razorpay --no-verify-jwt --project-ref oujnbjwrjqodmpbunjaw`. A CLI deploy uses the folder name, so it creates a function called `razorpay`: then change `PAYMENT_FUNCTION` in `order.html` to `'razorpay'` and change the Razorpay webhook URL to match.
- Settings: **Verify JWT** must stay **OFF** (Razorpay's webhook does not log in).
- **Secrets** (Edge Functions → Secrets): `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET`, `RAZORPAY_WEBHOOK_SECRET`. These exist only in Supabase, never in the code.
- Errors: Edge Functions → razorpay → **Logs**.

### 5.5 Free plan note
A free Supabase project is **paused after about 1 week with no visits**. If the site shows no menu, open the Supabase dashboard and press **Restore project**.

## 6. Razorpay (online payment)

Current mode: **TEST** (no real money). In test mode real customers should pick **Pay at counter**, and "Online · Paid" orders in Admin are not real money.

Test payment details: UPI `success@razorpay` (works) / `failure@razorpay` (fails); card `4111 1111 1111 1111`, any future date, any CVV.

### Switch to LIVE (real money): no website code change
1. Razorpay must approve the account: website `https://buddhahut.in` added, policy pages online (done), KYC and bank account complete.
2. Razorpay → turn **Test Mode OFF** → Account & Settings → **API keys** → **Generate key**. Save the Key ID (`rzp_live_…`) and the Key Secret in a safe place (not in this repo).
3. Supabase → Edge Functions → **Secrets** → set `RAZORPAY_KEY_ID` and `RAZORPAY_KEY_SECRET` to the live values.
4. Razorpay (in live mode) → Account & Settings → **Webhooks** → Add:
   - URL: `https://oujnbjwrjqodmpbunjaw.supabase.co/functions/v1/clever-action`
   - Events: `payment.captured`, `order.paid`
   - Secret: the same value as `RAZORPAY_WEBHOOK_SECRET` in Supabase
5. Pay for one cheap item with real UPI. Check that it shows **Paid** on the order page, in Admin and in Razorpay → Transactions. Refund it in Razorpay if you want.
6. If a key secret is ever leaked: Razorpay → API keys → **Regenerate**, then update the secret in Supabase.

Turn online payment off for a while: set `ONLINE_PAY_LIVE = false` in `order.html` and push.

## 7. Moving the project

### 7.1 To a new GitHub account or repository
1. Create an empty repository on GitHub.
2. In the project folder:
   ```bash
   git remote set-url origin https://github.com/<new-account>/<new-repo>.git
   git push -u origin main
   ```
3. New repo → **Settings → Pages** → Source: *Deploy from a branch* → `main` / `(root)` → Save. Custom domain: `buddhahut.in`, tick **Enforce HTTPS**.
4. Turn off Pages on the old repository so both do not claim the domain.

### 7.2 To a new domain
1. Put the new domain in the `CNAME` file and push (or set it in Settings → Pages).
2. At the domain seller (DNS): for the main domain add **A** records `185.199.108.153`, `185.199.109.153`, `185.199.110.153`, `185.199.111.153`; for `www` add a **CNAME** to `majalajamessnkmdr-web.github.io`.
3. Update the website address in Razorpay (Business website detail), the shop QR poster (Admin → QR Code → print again) and Supabase → Authentication → URL Configuration → Site URL.

### 7.3 To a new Supabase project
1. Create the project. In **SQL Editor** run, in this order: `schema.sql`, `takeaway_ordering.sql`.
2. **Authentication → Users → Add user**: create the admin email and `staff@buddhahut.in` (tick **Auto Confirm User**).
3. Run `staff_role.sql`, `prep_functions.sql`, `realtime_orders.sql`, `customer_bill.sql`, `staff_password.sql`, `staff_orders.sql`.
4. **Project Settings → API**: copy the Project URL and the publishable (anon) key into `SUPABASE_URL` / `SUPABASE_ANON_KEY` in **both** `index.html` and `order.html`.
5. Create the Edge Function (paste `supabase/functions/razorpay/index.ts`, Verify JWT **OFF**), add the 3 secrets, and set `PAYMENT_FUNCTION` in `order.html` to its URL name.
6. Change the Razorpay webhook URL to the new function URL.
7. Add the menu items again in Admin → Menu (data is not copied; to copy old data use Supabase → Table Editor → export CSV / import CSV).
8. Push, and test an order, the Prep List, a payment and the kitchen login.

### 7.4 To a new Razorpay account
Make new API keys and a new webhook (section 6, steps 2–4) and put the keys in the Supabase secrets. No code change.

## 8. After any change: quick test list

- [ ] Website opens, menu shows, **Start your order** works
- [ ] Place an order with name + mobile, **Pay at counter**
- [ ] Admin: the order appears by itself, status buttons work, **Mark all paid** works
- [ ] Kitchen login shows only Prep List and Orders; − + ✓ work; order status buttons work
- [ ] Order page: status changes show; **Your bill today** shows the total
- [ ] Online payment (test details) opens Razorpay and ends as Paid
- [ ] Check on a phone, not only on the computer

## 9. Common problems

| Problem | Likely cause / fix |
|---|---|
| Change not on the live site | Wait 2 minutes; check GitHub → Actions; Ctrl + F5 |
| Menu empty everywhere | Supabase project paused (section 5.5) or wrong `SUPABASE_URL`/key |
| Error mentioning `PGRST202` or "function not found" | An SQL file was not run. The message names the file: run it (section 5) |
| "permission denied" for staff | Expected for admin-only things; otherwise run `staff_role.sql` again |
| Online payment fails | Supabase → Edge Functions → razorpay → Logs; check the 3 secrets and test/live keys match |
| Paid online but order still "Unpaid" | Webhook missing or secret different (Razorpay → Webhooks; check it was added in the right mode) |
| Admin and staff tabs log each other out | Hard refresh both tabs (Ctrl + F5); each tab keeps its own login |
