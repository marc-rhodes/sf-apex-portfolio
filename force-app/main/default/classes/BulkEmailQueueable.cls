/**
 * BulkEmailQueueable
 *
 * Sends personalised HTML emails to a Campaign's Contacts via an external
 * REST email provider. Processes recipients in configurable chunks to respect
 * Salesforce's per-transaction callout limit, then self-chains to handle the
 * remainder asynchronously without platform event overhead.
 *
 * Patterns demonstrated:
 *   - Queueable + Database.AllowsCallouts for async REST callouts
 *   - Self-chaining for large datasets without hitting governor limits
 *   - CampaignMember.Status as the durable audit trail (Queued → Sent / Skipped / Bounced)
 *   - Named Credential for endpoint + secret management (no hardcoded URLs or keys)
 *   - Idempotent design: only processes members still in 'Queued' status so
 *     re-enqueuing after a partial failure is safe
 *   - Opt-out gate enforced at send time (not just at shortlist-build time)
 */
public class BulkEmailQueueable implements Queueable, Database.AllowsCallouts {

    @TestVisible private static final Integer CHUNK_SIZE   = 10;
    @TestVisible private static final String  CREDENTIAL   = 'Email_Provider';

    private final Id      campaignId;
    private final Integer chunkOffset;

    public BulkEmailQueueable(Id campaignId, Integer chunkOffset) {
        this.campaignId  = campaignId;
        this.chunkOffset = chunkOffset;
    }

    public void execute(QueueableContext ctx) {
        List<CampaignMember> chunk = [
            SELECT Id,
                   Contact.FirstName, Contact.LastName,
                   Contact.Email, Contact.HasOptedOutOfEmail
            FROM   CampaignMember
            WHERE  CampaignId = :campaignId
            AND    Status     = 'Queued'
            AND    Contact.Email != null
            LIMIT  :CHUNK_SIZE
            OFFSET :chunkOffset
        ];

        if (chunk.isEmpty()) return;

        Campaign campaign = [SELECT Name, Description FROM Campaign WHERE Id = :campaignId];
        List<CampaignMember> updates = new List<CampaignMember>();

        for (CampaignMember cm : chunk) {
            if (cm.Contact.HasOptedOutOfEmail) {
                updates.add(new CampaignMember(Id = cm.Id, Status = 'Skipped'));
                continue;
            }
            String messageId = callout(campaign, cm.Contact);
            updates.add(new CampaignMember(
                Id            = cm.Id,
                Status        = (messageId != null) ? 'Sent' : 'Bounced',
                Message_Id__c = messageId   // custom field; used by InboundWebhookReceiver for correlation
            ));
        }

        update updates;

        if (chunk.size() == CHUNK_SIZE) {
            System.enqueueJob(new BulkEmailQueueable(campaignId, chunkOffset + CHUNK_SIZE));
        }
    }

    // ── Private helpers ───────────────────────────────────────────────────────

    private String callout(Campaign c, Contact recipient) {
        String payload = JSON.serialize(new Map<String, Object>{
            'sender'      => new Map<String,String>{ 'name' => 'Your Company', 'email' => 'noreply@yourcompany.com' },
            'to'          => new List<Object>{
                                new Map<String,String>{
                                    'email' => recipient.Email,
                                    'name'  => (recipient.FirstName + ' ' + recipient.LastName).trim()
                                }
                             },
            'subject'     => c.Name,
            'htmlContent' => buildHtml(c, recipient)
        });

        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:' + CREDENTIAL + '/v3/smtp/email');
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/json');
        req.setHeader('accept', 'application/json');
        req.setBody(payload);

        try {
            HttpResponse res = new Http().send(req);
            if (res.getStatusCode() == 201) {
                Map<String,Object> parsed = (Map<String,Object>) JSON.deserializeUntyped(res.getBody());
                return (String) parsed.get('messageId');
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Email callout failed for ' + recipient.Email + ': ' + e.getMessage());
        }
        return null;
    }

    private String buildHtml(Campaign c, Contact recipient) {
        String first = String.escapeSingleQuotes(recipient.FirstName ?? '');
        String unsub = EncodingUtil.urlEncode(recipient.Email, 'UTF-8');
        return '<html><body>'
             + '<p>Hi ' + first + ',</p>'
             + '<p>' + (c.Description ?? '') + '</p>'
             + '<p style="font-size:11px;color:#888;">'
             + '<a href="https://yourcompany.com/unsubscribe?e=' + unsub + '">Unsubscribe</a>'
             + '</p></body></html>';
    }
}
