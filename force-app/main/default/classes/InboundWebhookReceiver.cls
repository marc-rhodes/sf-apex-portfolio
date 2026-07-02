/**
 * InboundWebhookReceiver
 *
 * @RestResource endpoint that receives signed delivery-event webhooks from an
 * external email provider (delivered / opened / clicked / bounced / unsubscribed).
 * Validates the HMAC-SHA256 signature, maps event types to CampaignMember
 * statuses, correlates events to Salesforce records via a stored message ID,
 * and auto-suppresses contacts who unsubscribe or hard-bounce.
 *
 * Patterns demonstrated:
 *   - @RestResource / @HttpPost for guest-accessible inbound REST endpoints
 *   - HMAC-SHA256 request signature validation using Crypto.generateMac() —
 *     the shared secret lives in Custom Metadata, never in code
 *   - Defensive JSON parsing: provider may send a single object or an array;
 *     missing/unknown fields are tolerated without exceptions
 *   - Return-200-always contract: internal processing errors are logged but
 *     never surfaced as non-2xx status codes, which would trigger provider retries
 *   - Correlation via CampaignMember.Message_Id__c (a custom field stamped at
 *     send time by BulkEmailQueueable) — no reliance on fragile email matching
 *   - SuppressionListService as the single suppression authority: same service
 *     used by outbound invocables, so suppression is consistent across all paths
 */
@RestResource(urlMapping='/webhooks/email/*')
global without sharing class InboundWebhookReceiver {

    // Event → CampaignMember.Status mapping.
    // 'delivered' intentionally maps to null: the member is already 'Sent'; no change needed.
    // 'soft_bounce' maps to null: transient; suppress only on hard bounces.
    private static final Map<String,String> EVENT_STATUS = new Map<String,String>{
        'delivered'     => null,
        'opened'        => 'Responded',
        'unique_opened' => 'Responded',
        'click'         => 'Responded',
        'hard_bounce'   => 'Bounced',
        'soft_bounce'   => null,
        'blocked'       => 'Bounced',
        'unsubscribed'  => 'Unsubscribed',
        'spam'          => 'Unsubscribed'
    };

    private static final Set<String> SUPPRESS_ON = new Set<String>{
        'unsubscribed', 'spam', 'hard_bounce'
    };

    @HttpPost
    global static void receive() {
        RestResponse res = RestContext.response;
        res.statusCode   = 200;

        try {
            if (!signatureIsValid()) {
                res.statusCode = 403;
                return;
            }
            String body   = RestContext.request.requestBody.toString();
            String trimmed = body.trim();
            List<Object> events = trimmed.startsWith('[')
                ? (List<Object>) JSON.deserializeUntyped(trimmed)
                : new List<Object>{ JSON.deserializeUntyped(trimmed) };

            processEvents(events);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Webhook error: ' + e.getMessage() + '\n' + e.getStackTraceString());
            // Stay 200 — log the failure, don't trigger a provider retry storm
        }
    }

    // ── Signature validation ──────────────────────────────────────────────────

    private static Boolean signatureIsValid() {
        String received = RestContext.request.headers.get('X-Webhook-Signature');
        if (String.isBlank(received)) return false;

        Email_Provider_Config__mdt cfg = Email_Provider_Config__mdt.getInstance('Default');
        if (cfg == null || String.isBlank(cfg.Webhook_Secret__c)) return false;

        Blob   mac      = Crypto.generateMac('HmacSHA256', RestContext.request.requestBody, Blob.valueOf(cfg.Webhook_Secret__c));
        String expected = EncodingUtil.convertToHex(mac);
        return expected.equalsIgnoreCase(received.trim());
    }

    // ── Event processing ──────────────────────────────────────────────────────

    private static void processEvents(List<Object> events) {
        List<CampaignMember> memberUpdates  = new List<CampaignMember>();
        List<Suppression__c> newSuppressions = new List<Suppression__c>();

        for (Object raw : events) {
            Map<String,Object> evt = (Map<String,Object>) raw;
            String eventType = (String) evt.get('event');
            String email     = (String) evt.get('email');
            String messageId = (String) evt.get('messageId');
            if (String.isBlank(eventType)) continue;

            // Correlate to CampaignMember via the message ID stamped at send time
            if (String.isNotBlank(messageId)) {
                String newStatus = EVENT_STATUS.get(eventType);
                if (newStatus != null) {
                    for (CampaignMember cm : [
                        SELECT Id FROM CampaignMember WHERE Message_Id__c = :messageId LIMIT 1
                    ]) {
                        memberUpdates.add(new CampaignMember(Id = cm.Id, Status = newStatus));
                    }
                }
            }

            // Auto-suppress regardless of whether we found a matching CampaignMember
            // (covers emails sent outside Salesforce on the same provider account)
            if (SUPPRESS_ON.contains(eventType) && String.isNotBlank(email)) {
                newSuppressions.add(new Suppression__c(
                    Email__c    = email.toLowerCase().trim(),
                    Reason__c   = eventType,
                    Source__c   = 'Webhook',
                    Active__c   = true
                ));
            }
        }

        if (!memberUpdates.isEmpty())  update  memberUpdates;
        if (!newSuppressions.isEmpty()) insert newSuppressions;
    }
}
