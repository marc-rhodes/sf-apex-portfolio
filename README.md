# Salesforce Apex Portfolio

Production-pattern Apex and LWC demonstrating how I approach real-world Salesforce development challenges. Each class is a clean, standalone implementation of a pattern I've built in production — anonymised so nothing here is client-specific or proprietary.

---

## Classes

### [`BulkEmailQueueable`](force-app/main/default/classes/BulkEmailQueueable.cls)
Sends personalised HTML emails to a Campaign's Contacts via an external REST email provider.

**Key techniques:** Queueable + `Database.AllowsCallouts`, self-chaining for large datasets, Named Credential for endpoint/secret management, idempotent design (re-safe on partial failures), opt-out gate enforced at send time, `CampaignMember.Status` as the durable audit trail.

---

### [`GdprErasureService`](force-app/main/default/classes/GdprErasureService.cls)
`@InvocableMethod` for GDPR Article 17 ("Right to Erasure") requests — callable directly from a Flow or Screen Flow.

**Key techniques:** Bulk-safe `@InvocableMethod` with typed inner request/result classes, `ContentDocument` cascade deletion (removes all version history in one DML), `without sharing` with documented intent, per-request defensive error handling, thin audit trail written back to the originating Case.

---

### [`SuppressionListService`](force-app/main/default/classes/SuppressionListService.cls)
Shared service for checking whether an email address or domain is suppressed. Used by outbound invocables, lead flows, and the webhook receiver so suppression logic lives in one place.

**Key techniques:** Custom Metadata as the data source (deployable, sandbox-safe, zero DML), static transaction-level cache (one SOQL per transaction regardless of callers), typed `SuppressionSets` value object, centralised domain extraction used identically across all callers.

---

### [`InboundWebhookReceiver`](force-app/main/default/classes/InboundWebhookReceiver.cls)
`@RestResource` endpoint for receiving signed delivery-event webhooks (opened / clicked / bounced / unsubscribed) from an external email provider.

**Key techniques:** HMAC-SHA256 signature validation via `Crypto.generateMac()`, shared secret in Custom Metadata, defensive JSON parsing (handles single object or array), return-200-always contract (internal errors logged, never retried), message-ID correlation to `CampaignMember`, auto-suppression on unsubscribe/bounce via `SuppressionListService`.

---

## Architecture note

These four classes are designed to work together:

```
Flow / Screen Flow
       │
       ▼
BulkEmailQueueable  ──── stamps Message_Id__c on each CampaignMember
       │
       ▼ (async, self-chaining)
External email provider
       │
       ▼ (webhook callback)
InboundWebhookReceiver
       │
       ├── updates CampaignMember.Status via Message_Id__c correlation
       └── auto-suppresses via SuppressionListService
                               │
                               └── also used by BulkEmailQueueable and any
                                   other outbound path at send time
```

---

## About

Marc Rhodes — CTO & Salesforce Developer based in Hanau, Germany.

- [LinkedIn](https://www.linkedin.com/in/marc-rhodes-9314b6266/)
- [Portfolio](https://sites.google.com/view/marcrhodes)
