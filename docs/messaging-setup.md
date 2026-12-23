# Setting up texting (Twilio) and email (SendGrid)

DM Samurai works without either. Connect them to send payment reminders, receipts, visit confirmations and replies from the
Inbox, and to receive customers' texts and email replies. Each rooftop connects its own accounts under
**Rooftop → Integrations** (owners only). You pay Twilio and SendGrid directly; DM Samurai adds nothing.

In this guide, replace `https://dms.yourdealership.com` with your DM Samurai address and `yourdealership.com` with your domain.

| Part | Who does it | Time |
|---|---|---|
| [1. Twilio: texting](#1-twilio-texting) | Dealer (owner) | 30 min, plus 1–3 weeks for A2P approval |
| [2. SendGrid: email](#2-sendgrid-email) | Dealer (owner) | 30 min, plus DNS time |
| [3. Email replies into the Inbox](#3-email-replies-into-the-inbox) | Whoever runs the server | 20 min, plus DNS time |

---

## 1. Twilio: texting

### 1.1 Create the account and buy a number
1. Sign up at [twilio.com](https://www.twilio.com) and upgrade from the trial (a trial account only texts numbers you've verified).
2. **Phone Numbers → Manage → Buy a number.** Pick a local number with **SMS** (and MMS if you want pictures). This is the
   number customers will see and text back.

### 1.2 Register for A2P 10DLC (US texting)
US carriers block business texts from local numbers that aren't registered. Registration has two parts:
- **Brand**: your business (legal name, EIN, address).
- **Campaign**: what you text about. "Mixed" or "Customer care" fits most dealers: payment reminders, receipts, appointments.

In the Twilio Console: **Messaging → Regulatory Compliance (Trust Hub)**, register the brand, then create a **Messaging Service**,
add your number to it, and register the campaign on that Messaging Service. Approval usually takes days to a few weeks.

Until the campaign is approved, DM Samurai still lets staff text customers by hand (Inbox, "Send now" buttons), but holds back
automatic texts (reminders, past-due notices), because carriers filter those from unregistered numbers.

### 1.3 Connect Twilio in DM Samurai
**Rooftop → Integrations → Texting (Twilio):**
1. **Account SID** (starts with `AC`) and **Auth token**: both on the Twilio Console's home page.
2. **Messaging Service SID** (starts with `MG`): Messaging → Services → your service. Optional, but needed for A2P.
3. Tick **Send texts from this rooftop**, then **Save and test connection**.
4. Under **Sending numbers**, **Add number**: your Twilio number, and the **Brand registration** and **Campaign
   registration** statuses. Set both to **Approved** once Twilio approves them: that's what turns automatic texts on.

### 1.4 Receive texts (Inbox, STOP/HELP)
In the Twilio Console, open your number (**Phone Numbers → Manage → Active numbers**), or your Messaging Service if the number is
in one: under **Messaging**, set **A message comes in** to

```
https://dms.yourdealership.com/webhooks/twilio/sms      (HTTP POST)
```

Customers' texts then show in the Inbox. **STOP** (and STOPALL, UNSUBSCRIBE, CANCEL, END, QUIT) puts the number on
do-not-contact and ticks "Do not contact" on the customer; **START** lets account texts through again; **HELP** answers with the
rooftop's name and phone. Twilio may also answer STOP/HELP itself (Advanced Opt-Out); DM Samurai records them either way.

Delivery updates ("Delivered", "Not delivered") need no setup: DM Samurai asks Twilio for them with each text it sends.

### 1.5 Check it
Integrations → **Send a test text to** your own phone → **Send test**. Then text the Twilio number from your phone: it should appear in the
Inbox within 15 seconds.

---

## 2. SendGrid: email

> Without SendGrid, email can go through any SMTP server (your email host, Google Workspace, Microsoft 365): choose
> **Send with: SMTP server** and enter its details. You don't get delivery tracking or replies in the Inbox that way.

### 2.1 Create the account
Sign up at [sendgrid.com](https://sendgrid.com). SendGrid is now part of Twilio, so its settings may open inside the Twilio Console.

### 2.2 Authenticate your domain (so mail doesn't land in spam)
**Settings → Sender Authentication → Authenticate Your Domain.** Choose your DNS host, enter `yourdealership.com`, and add the
CNAME records SendGrid shows at your DNS host. Click **Verify** once they're in (DNS can take up to a day).

### 2.3 Create an API key
**Settings → API Keys → Create API Key**, choose **Restricted Access** with **Mail Send: Full Access** and **Sender Authentication:
Read Access** (so DM Samurai can tell you whether your domain is authenticated), and copy the key (starts with `SG.`). SendGrid
shows it only once.

### 2.4 Connect SendGrid in DM Samurai
**Rooftop → Integrations → Email:**
1. **Send with: SendGrid**, and paste the **SendGrid API key**.
2. **From name** (your dealership) and **From address**, on the domain you authenticated, e.g. `sales@yourdealership.com`.
3. **Replies go to** (optional): where customers' replies go. If the server has email replies set up (part 3), replies to
   customer emails go to the Inbox instead.
4. Tick **Send email from this rooftop**, then **Save and test connection**. It warns you if the domain isn't authenticated.

### 2.5 Delivery updates, bounces and unsubscribes
In SendGrid: **Settings → Mail Settings → Event Webhook** (the **Event** tab in the Twilio Console):
1. **Post URL:** `https://dms.yourdealership.com/webhooks/sendgrid/events`
2. Tick **Delivered, Bounced, Dropped, Spam Reports, Unsubscribe, Group Unsubscribe**. Opened and Clicked are optional.
3. Turn on **Signature Verification** (Signed Event Webhook), enable the webhook and save.
4. Open it again and copy the **Verification Key** (starts with `MFkw…`). Paste it into Integrations → Email →
   **Signed Event Webhook verification key**, and save.

Emails then move from "Sent" to "Delivered" (or "Bounced"), and bounces, spam reports and unsubscribes go on the do-not-contact
list. Without the key, DM Samurai ignores SendGrid's updates.

### 2.6 Check it
Integrations → **Send a test email to** yourself → **Send test**. Within a minute it should show **Delivered** in the list.

---

## 3. Email replies into the Inbox

This is a server setting, done once for every rooftop on the server, by whoever runs it (it edits the server's `.env`). It works
whichever way the rooftops send email (SendGrid or SMTP), but needs a SendGrid account for receiving.

How it works: every email to a lead or customer carries a Reply-To like `m-<id>@reply.yourdealership.com`. That subdomain's mail
goes to SendGrid, which posts each reply to DM Samurai, and it lands in the customer's conversation as unread.

### 3.1 DNS: a subdomain just for replies
At your DNS host, add **one MX record** on a new subdomain. Don't touch your main domain's MX records, or your normal email stops.

| Type | Name | Value | Priority |
|---|---|---|---|
| MX | `reply` | `mx.sendgrid.net` | 10 |

Check it with `dig +short MX reply.yourdealership.com` (it should show only `10 mx.sendgrid.net.`).

### 3.2 A secret for the webhook
SendGrid can sign Inbound Parse posts only on some accounts, and only through its API. The simple way works on every account: a
long random secret in the webhook address. On the server:

```
openssl rand -hex 32
```

Keep the result like a password. Anyone who knows the full webhook address could post fake replies into conversations (they
can't read or send anything).

### 3.3 Inbound Parse in SendGrid
**Settings → Inbound Parse → Add Host & URL:**
- **Receiving domain:** `reply` . `yourdealership.com`
- **Destination URL:** `https://dms.yourdealership.com/webhooks/sendgrid/inbound/<the secret>`
- **Check incoming emails for spam:** on. **POST the raw, full MIME message:** off.

### 3.4 The server's `.env`
Add, then restart (`docker compose up -d app worker`):

```
INBOUND_EMAIL_DOMAIN=reply.yourdealership.com
SENDGRID_INBOUND_SECRET=<the secret>
```

> If your SendGrid account can sign Inbound Parse (create a security policy with `signature.enabled` through SendGrid's API and
> attach it to the parse setting), you can use `SENDGRID_INBOUND_PUBLIC_KEY=<its public key>` and the plain URL
> `/webhooks/sendgrid/inbound` instead of the secret. That's the stronger option.

### 3.5 Check it
Send yourself an email from the Inbox (**Send email**) and reply to it. The reply should appear in the conversation within 15
seconds, without the quoted earlier email. Attachments are listed by name but not saved.

Replies come back only for emails sent after this is set up: older emails carry the old reply-to address.

---

## Troubleshooting

| What you see | Likely cause |
|---|---|
| "Not sent: Texting isn't set up for this rooftop" | Twilio not saved, **Send texts** unticked, or no active sending number |
| Automatic texts "Not sent: …A2P 10DLC campaign isn't approved" | Set **Campaign registration** to Approved once Twilio approves it |
| "Not sent: They opted out of texts (replied STOP)" | The customer texted STOP; they can text START to undo it |
| Texts from customers don't show in the Inbox | "A message comes in" URL missing or not HTTP POST; or the auth token in Integrations is old |
| Emails stay at "Sent" | Event Webhook URL or verification key missing, or the key is from another webhook |
| Email replies don't show | The MX record (3.1); the secret in SendGrid's URL not exactly the one in `.env` (nothing is logged for the secret URL, on purpose); the app not restarted after editing `.env`; or the reply was to an older email |
| Mail lands in spam | Domain not authenticated in SendGrid (2.2), or the From address isn't on that domain |
