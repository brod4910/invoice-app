# Invoices

An iPhone app for a self-employed tradesperson who isn't comfortable with technology. Open the app, tap the big red button, talk through the job you just finished, and tap Stop. The app writes up the job with line items and prices, and with one more tap puts a formatted invoice in your Gmail drafts. You check the draft in Gmail and press Send yourself. The app never sends email on its own.

## How it works

| Step | Where it runs | Code |
| --- | --- | --- |
| Record the job | iPhone | `App/Sources/Services/AudioRecorder.swift` |
| Speech to text | iPhone, on-device (iOS 26 SpeechAnalyzer, falls back to SFSpeechRecognizer) | `Transcriber.swift` |
| Pull out client, items and prices | iPhone, with Apple's free on-device model (Foundation Models). Optional fallback: a Cloudflare Worker calling Claude | `OnDeviceExtractor.swift`, `proxy/` |
| Review, edit, add more to jobs | iPhone (SwiftData) | `App/Sources/Views/` |
| Invoice email | iPhone makes a PDF invoice and a short cover note; Gmail API creates a draft with the PDF attached | `InvoiceCore/`, `GmailClient.swift`, `GoogleAuth.swift` |

Apple's extraction model processes the transcript locally. Gmail, Maps and optional proxy features can still use the network. On-device AI needs an iPhone with Apple Intelligence (iPhone 15 Pro or newer) with it turned on in Settings. The Simulator uses your Mac's Apple Intelligence. If the phone has no signal, recordings are kept and processed when the app is next opened.

Both extraction paths receive the recording purpose and relevant job context. The app checks price evidence against the new recording, including spoken amounts such as “two fifty.” Older proxies without price quotes use transcript checks alone. Missing prices need review. A verified sent invoice can supply a spelling hint for a repeated client or address answer. The proxy receives the hint with the current request, without prior audio or trial records.

Run the InvoiceApp scheme's tests in Xcode for the shared validation examples. Run `npm run typecheck` and `npm test` in `proxy/` for the server contract. These tests use sample responses. Check recognition accuracy separately with real recordings on the target phone. Changes in `proxy/src/` require a separate Worker deployment.

## Saving a new property

The app automatically checks Gmail Sent for invoice addresses after sign-in. The first scan covers past invoices. Later scans check newer mail. A sent invoice with a matching PDF and recipients can also add its job address when the app checks its status. A draft alone never triggers this import.

Addresses must match a single existing client through their saved recipients. The history scan reads invoice cover notes and labeled work locations in text-based PDFs on the phone. It skips unclear matches, image-only invoices without readable addresses, and generic billing addresses. It creates no clients, invoices or monthly charges. Under **Settings → Advanced settings → Properties from sent invoices**, check progress or run a full scan again after updating a client's email.

Under **Settings → Clients & properties**, open a client to see their properties, job counts and unsaved addresses from older jobs. You can still add an address manually.

## Invoice safety trial

Open **Settings → Advanced settings → Invoice safety trial**. Direct sending stays off. Keep using **Save to Gmail** or **Review invoice first** and send manually in Gmail. The trial starts with new customer drafts saved on this phone, including monthly invoices. It skips the private job-record draft. Failed saves and edits made before the first successful draft are outside the report.

- Each invoice counts once. Its first result stays fixed. Check the detail view for subsequent draft changes and the latest result. Totals above $1,000 trigger review by default. Change the limit in the report.
- After sending manually, open the app or use **Check sent invoices**. A match requires the expected Gmail conversation and subject, the same visible recipient list and a matching PDF hash. Missing evidence stays unverified. A missing draft without a matching sent message appears as removed.
- Open a matched entry and verify the recipients only if you recognize them. Verification applies to that Gmail account, client and exact recipient list. Remove verification in the report. Address checks use a matching saved property or the same address on a matched invoice for verified recipients.
- **Passed, then changed** deserves particular attention. A change can be intentional. A match can still contain a mistake nobody corrected. The report cannot verify the email body, photo contents or linked files in Sent mail.
- The local trial file stores contact and invoice details, amounts, change indicators, Gmail identifiers and hashes. It contains no audio, transcripts or PDF bytes. It survives job deletion and sign-out. Only the signed-in account’s entries are shown. Restoring jobs from Gmail does not restore trial history.

## Layout

- `App/` – the SwiftUI app
- `InvoiceCore/` – a plain Swift package with the logic that doesn't need a phone: money, invoice layout, the email (MIME) format with the PDF attachment, client name matching. It has unit tests.
- `proxy/` – optional. A small Cloudflare Worker that calls Claude, for phones without Apple Intelligence. It holds the Anthropic API key so it never ships inside the app
- `project.yml` – the Xcode project, generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen). The app has no third-party dependencies; Google sign-in uses Apple's built-in web sign-in sheet.

## One-time setup

You need a Mac with Xcode 26, an Apple Developer account (for TestFlight) and a Google account. The Cloudflare account and Anthropic API key are only needed for the optional server in step 1.

### 1. Extraction server (optional)

Skip this if the phone has Apple Intelligence. It's only used on phones that can't run Apple's on-device model.

```sh
cd proxy
npm install
npx wrangler login
npx wrangler secret put ANTHROPIC_API_KEY   # paste your Anthropic key
npx wrangler secret put APP_TOKEN           # paste a long random string, e.g. from `openssl rand -hex 32`
npx wrangler deploy                         # prints your https://invoice-extract.<you>.workers.dev URL
```

Run `npm test` to check it locally.

### 2. Google sign-in for Gmail drafts

1. In [Google Cloud Console](https://console.cloud.google.com/), create a project and enable the **Gmail API**.
2. Set up the **OAuth consent screen** (External). Add the scope `https://www.googleapis.com/auth/gmail.compose`, and add your dad's Gmail address as a **test user**.
3. Create an **OAuth client ID** of type **iOS**, with your app's bundle ID. Note the client ID and the "iOS URL scheme" (the reversed client ID).

Heads up: while the Google project is in "Testing" mode, Google may ask your dad to sign in again about once a week. The app will show "Please sign in to Gmail again" when that happens. Getting the app verified by Google removes this, but is a longer process.

### 3. Build the app

```sh
brew install xcodegen
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig   # fill in your values
xcodegen
open InvoiceApp.xcodeproj
```

Pick your dad's iPhone (or a simulator) and press Run. To install it on his phone for the long term, use Product → Archive and upload to TestFlight.

Run the unit tests with ⌘U, or `swift test` inside `InvoiceCore/`.

### 4. First run on your dad's phone

Open **Settings** (gear icon, top right) and fill in the business name, phone, payment terms, sales tax (leave 0 for none) and the first invoice number. Then tap **Sign in to Gmail** with his account.

## Using it

- **Record a job:** the big red button. Say who it was for, their email, what you did, and the price of each part.
- **Stopped by accident?** Tap **Oops, keep talking** right away, or later open the job and tap **Add more to this job**.
- **Repeat clients:** say the client's name, the address, or both. If they match one past client, the job is linked to them and their email is filled in. A repeat client with only one past address gets that address automatically. If it's unclear (two clients with that name, or the name and address belong to different clients), the email is left blank and the job asks **Which client is this?**
- **Monthly clients (properties and units):** in Settings → **Clients & properties**, give a client their properties (address, optional name like "Oak Apartments"), each property's units, and its **monthly charges** (for the whole property or one unit). A property with monthly charges gets one invoice on the **last day of every month**: the monthly charges plus every extra job recorded there that month, grouped by unit with a subtotal per unit. A client with three properties gets three invoices. Properties with no monthly charges, and clients with none, keep getting one invoice per job.
  - Recording extra work: just say where it was ("Oak Street, unit 2B, replaced the faucet, 120"). Claude is given the list of properties and units and picks the property and unit; if it can't tell, the address decides, and if that doesn't either the job asks **Which property was this?** Work at a new address becomes a new property of that client (no monthly charges), so it's known next time.
  - On the last day of the month the first screen shows **N monthly invoices to check**. Each opens the invoice; **Put in Gmail drafts** drafts it with the private record of everything said. **Don't bill this month** skips a month; its extra work moves to the next one.
  - Once a month's invoice is in Gmail, work recorded after that goes on the next month's invoice. Once it's been sent, it is never drafted again.
  - **Built-in client list:** put the list at `Config/monthly-clients.json` (gitignored; it holds client names, emails and prices) and build. The app loads it by itself on first launch, and again whenever a new build carries a changed file. On a reload, anything changed in the app since (an email, a property name, a property's monthly charges) is kept, and properties deleted in the app stay deleted. Builds work without the file.
  - **Load from a file** (Clients & properties) reads a `.json` file of clients, properties, units and monthly charges, made from the old spreadsheets. Matching clients and properties are updated, not doubled; monthly charges in the file replace the property's. Format: `{"clients":[{"name":"…","email":"…","properties":[{"name":"…","address":"…","units":["1","2B"],"monthly":[{"description":"…","unit":"2B","price_cents":8000}]}]}]}`
- **Jobs from email:** the app looks at the last two weeks of inbox mail from clients, people Dad has emailed, and himself (mail he forwarded). Claude (Sonnet, `/read-emails`) keeps only real work requests; newsletters, receipts and personal mail are dropped. They show on the first screen under **New jobs from email** with **Start this job** and **Not a job** (remove it, or never show mail from that sender again; Settings → **Jobs from email** undoes that). On a job at the same address, the job screen asks **Found an email from Ryan about 123 Oak St. Use it?** Using an email keeps the request and photos with the job. The request and any quoted budget do not create billable items. Record completed work and prices separately. Pull down on the first screen to check right away.
- **Share button (new clients), turned off for now:** not built into the app; see `ShareExtension/share-target.yml` to turn it back on. When on: in Gmail, Mail or Messages, select the text of the message, tap **Share**, and pick **Invoices**; in Photos, pick photos and do the same. The next time the app opens it makes a new job from it and opens it. The first time, Invoices may need turning on under **More** in the Share sheet. The share is passed to the app through an App Group (`group.<bundle id>`); Xcode's automatic signing registers it.
- **Fix anything:** tap an item to change it, or tap the client name.
- **Send the invoice:** **Make invoice → Put in Gmail drafts**, then open Gmail, check it, and press Send.
- **Accounting:** Settings → **Export for accounting**. Pick a date range and share two CSV files (one row per invoice, one row per item) that open in Excel, Numbers or Google Sheets and import into most accounting software.
- **Deleting a job** also removes its linked unsent invoice and private job record drafts after confirmation. Sent mail and monthly drafts stay in Gmail. If a restored invoice is linked by number alone, check and discard the matching draft in Gmail first. If cleanup is interrupted, the job stays on the phone and you can retry. Drafts already removed cannot be recovered.
- **Changed something after drafting?** The job shows **This job changed after the Gmail draft was made** with an **Update Gmail draft** button, which overwrites the same draft (same invoice number). If the draft was already sent or deleted in Gmail, a new one is made and the app says so.
