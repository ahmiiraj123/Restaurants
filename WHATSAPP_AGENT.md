# Table & Thyme / Ahmar's Restaurants — WhatsApp AI Agent

## Status / demo only

- `whatsapp-agent.html`: WhatsApp-style browser chat. No WhatsApp SDK, external LLM, actual WhatsApp traffic, payment gateway, or production order submission.
- `whatsapp-owner.html`: deliberately unauthenticated **mock** dashboard. It only reads and updates this browser's isolated localStorage key `tt-whatsapp-demo-orders-v1`. A different device/browser has its own demo orders. Use fictional names, phones and addresses; clear the demo when finished. Do not use this store for real orders.
- `whatsapp-menu.js` performs only anonymous GET requests to the same public Supabase menu/category tables and restaurant ID used by `index.html`. The existing browser-safe anonymous key is reused, not a service-role key. No fallback prices are invented: if the menu cannot be read, retry; ordering remains unavailable.
- `whatsapp-agent-core.js` holds deterministic menu matching, integer-penny arithmetic, validation, checkout transitions and local order status. It is not yet a connected AI model. Ambiguous, unknown, mixed or invalid orders are rejected as a whole with clarification, not guessed. Type exact item names or unique aliases. All payment status and estimates are simulations; no service/delivery fees are added.
- Payment configuration seam: `TTWhatsApp.SETTINGS` explicitly sets `paymentProvider: 'mock'`, `realPaymentLinkEndpoint: null`. The local link opens a mock dialog and never accepts card details. Do not enable payments simply by changing browser constants.
- No production data or schema changes. QR, table-less advance ordering, kitchen, waiter, management and session behavior remain separate.

## Proposed production architecture (not deployed)

Customer → official Meta WhatsApp Cloud API → HTTPS webhook → durable event inbox / queue → conversation engine (optional constrained LLM tool calls) → authoritative server-side menu, basket, quote and payment link → signed payment webhook → confirmed order → authenticated owner queue → optional restaurant kitchen integration after owner approval. Never trust browser localStorage, a text message claiming payment, or LLM-provided prices; production logic must calculate order totals in integer minor units using server-side availability and prices, service/delivery eligibility and fees. Confirm updated quote if anything changes. Keep an auditable event/state history and support human handoff for allergies, errors or ambiguity.

### Webhook endpoint contract

Deploy a small HTTPS backend (e.g. Supabase Edge Functions or a separate Node service; GitHub Pages cannot host a secret-bearing webhook). Example routes are **contracts, not existing endpoints**:

- `GET /webhooks/whatsapp?hub.mode=subscribe&hub.verify_token=...&hub.challenge=...`: if supplied verify token matches server secret and mode is subscribe, return challenge verbatim with 200; otherwise 403. Never log token.
- `POST /webhooks/whatsapp`: require valid `X-Hub-Signature-256` HMAC-SHA256 computed over the exact raw request body with Meta app secret; compare constant-time before parsing. Validate account/number IDs, request body size, event types. Persist/deduplicate inbound `messages[].id` in a durable inbox (unique immutable ID), then return 200 quickly after acceptance. Process async, bounded retry and dead-letter queue. Handle statuses independently; ignore unsupported payloads safely. If persistence fails, return retryable error.
- `POST /api/orders/:id/payment-link`: internal authenticated server route; calculate amount from confirmed quote, validate order/restaurant/identity, idempotently create hosted Stripe Checkout Session or equivalent. Return short-lived URL; bind provider object/order ID. Never take card details in WhatsApp or browser code.
- `POST /webhooks/payment`: validate provider's signature on raw body, deduplicate provider event ID, verify order reference, GBP amount, payment state and currency against persisted quote; make confirmation atomic/idempotent. Handle failed/expired/async payments. Never infer payment from a return URL. Only send real order to production kitchen after successful verified payment (or an explicitly supported approved alternative) and owner sign-off.
- `GET /api/whatsapp/orders`, `POST /api/whatsapp/orders/:id/transition`: authenticated owner/authorized staff role, server-side restaurant membership, tenant isolation and valid status transitions. No public access to customer addresses. Dispatch notifications via queue; use approved templates outside allowed service windows.

### Example inbound (illustrative, fake IDs)

```json
{
  "object": "whatsapp_business_account",
  "entry": [{
    "id": "<WABA_ID>",
    "changes": [{
      "field": "messages",
      "value": {
        "messaging_product": "whatsapp",
        "metadata": {"display_phone_number": "<BUSINESS_NUMBER>", "phone_number_id": "<PHONE_NUMBER_ID>"},
        "contacts": [{"profile": {"name": "Demo Customer"}, "wa_id": "<CUSTOMER_WA_ID>"}],
        "messages": [{"from": "<CUSTOMER_WA_ID>", "id": "wamid.EXAMPLE", "timestamp": "1760000000", "type": "text", "text": {"body": "Two chicken burgers please"}}]
      }
    }]
  }]
}
```

Resolve names/quantities against current catalog; do not assume those example dishes exist. Support interactive reply payloads and new identifiers/metadata per the current Meta API version.

### Example outbound (illustrative; not sent)

`POST https://graph.facebook.com/<GRAPH_API_VERSION>/<PHONE_NUMBER_ID>/messages`
with `Authorization: Bearer <META_ACCESS_TOKEN>`, JSON body:

```json
{
  "messaging_product": "whatsapp",
  "to": "<CUSTOMER_WA_ID>",
  "type": "text",
  "text": {"body": "Welcome to Table & Thyme. Would you like to see today's menu?"}
}
```

Outside the customer service window use approved relevant templates, not arbitrary text. Check current WhatsApp message policies, template categories and pricing before launch.

### Server-only environment variables

```dotenv
# examples ONLY — set securely in backend host's secret manager, never GitHub/frontend
META_GRAPH_API_VERSION=<supported_version>
META_APP_ID=<app_id>
META_APP_SECRET=<secret>
META_WABA_ID=<business_account_id>
META_PHONE_NUMBER_ID=<phone_number_id>
META_ACCESS_TOKEN=<server_side_system_user_token>
META_WEBHOOK_VERIFY_TOKEN=<random_high_entropy_secret>
SUPABASE_URL=<project_url>
SUPABASE_SERVICE_ROLE_KEY=<server_only_secret_if_required>
PAYMENT_PROVIDER=stripe
STRIPE_SECRET_KEY=<test_key_first>
STRIPE_WEBHOOK_SECRET=<signing_secret>
PUBLIC_RETURN_URL=<https_url>
ORDER_DB_URL=<private_connection_if_needed>
# optional AI layer, never required for demo
AI_PROVIDER_API_KEY=<server_only_secret>
```

Use smallest permissions, restricted backend network/service identity, secret rotation and monitoring. Do not store real tokens in this repository, browser JS or chat. Do not expose service-role keys via public endpoints.

## Meta setup checklist

1. Open [Meta Business Suite](https://business.facebook.com/) and create/select Ahmar's business portfolio. Complete Meta business verification and display-name review where requested.
2. Open [Meta for Developers](https://developers.facebook.com/apps/), create/select a business app with WhatsApp Business Platform, create/select a WhatsApp Business Account (WABA), and use the Cloud API setup. Use Meta test number/test recipients first.
3. Add a business-owned phone number in WhatsApp Manager. Verify ownership using Meta's SMS/voice verification and register the number with a two-step PIN. If it is already registered with the WhatsApp app or another provider, check official migration/coexistence eligibility before making changes; don't disconnect the existing number unexpectedly. Save WABA ID and phone number ID, not PIN or verification code in chat.
4. Create a least-privilege backend system user/token with appropriate WhatsApp Business assets and permissions (typically `whatsapp_business_messaging` and `whatsapp_business_management`); store token, app secret and verify token in backend secrets. Confirm app mode/permissions and review requirements for intended use.
5. Deploy the HTTPS backend, set callback URL and verify token in Meta app's WhatsApp webhook configuration, subscribe to `messages` on the WABA, and verify signature handling, retries, idempotency and message status handling.
6. Configure delivery area, address verification, fees, service hours, ETA policy, menu availability, customer consent/privacy and agent-to-human handoff. Prepare relevant utility templates for order updates; secure approval if needed.
7. Connect payment provider in test mode; confirm successful, failed, duplicate, delayed, expired and refund scenarios. Compare payment amount to server quote before pushing order to kitchen. Choose Stripe Checkout Sessions or payment links generated server-side; alternatives include Square payment links or another hosted checkout with verified webhooks.
8. Test on official test/opted-in recipients with a staging database. Confirm staff auth and separation of production restaurants. Obtain approval before switching to a real business number, live payment keys and real kitchen integration. Meta and payment provider fees may apply; check current terms.

Official references:
- [WhatsApp Business Platform overview](https://developers.facebook.com/documentation/business-messaging/whatsapp/overview)
- [Meta webhook setup](https://developers.facebook.com/docs/graph-api/webhooks/getting-started)
- [Business number registration](https://developers.facebook.com/docs/graph-api/reference/whats-app-business-account-to-number-current-status/register)
- [Stripe hosted Checkout / webhook fulfillment](https://docs.stripe.com/checkout/fulfillment)

## Privacy, security and consent

Use official Cloud API only; no unofficial scraping/personal-account automation. Limit data to fulfillment needs. Show privacy notice at collection, obtain appropriate consent/opt-in for proactive messaging; separate service communications from marketing, honor opt-out, never send unsolicited marketing. Verify relevant UK privacy/consumer requirements before launch, retention/deletion, access rights, encryption, least privilege, rate limits, replay prevention, audit trail, redacted logs, tenant isolation, and backups. Don't store card data. Treat chat as untrusted text: prevent injection, restrict tools to explicit validated actions, never let an AI modify prices or mark a payment successful. Minimize address/phone access and handle human escalation. No demo data is copied into the production DB.
