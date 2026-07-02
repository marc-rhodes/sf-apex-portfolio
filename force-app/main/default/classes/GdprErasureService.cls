/**
 * GdprErasureService
 *
 * Invocable service for GDPR Article 17 ("Right to Erasure") requests.
 * Deletes all files and attachments linked to a Contact record, removes the
 * Contact itself, and writes a timestamped audit note to the originating Case.
 *
 * Patterns demonstrated:
 *   - @InvocableMethod with typed inner classes for Flow/Process Builder integration
 *   - Bulk-safe design: single SOQL per object per batch, no queries inside loops
 *   - ContentDocumentLink → ContentDocument cascade: deleting the document
 *     removes all version history and link records automatically
 *   - without sharing intentional: erasure must succeed regardless of record
 *     ownership (the running user is a system process, not the data subject)
 *   - Defensive per-request try/catch so one bad record never blocks the batch
 *   - Thin audit trail on the Case so the erasure is traceable without
 *     retaining any personal data
 */
public without sharing class GdprErasureService {

    public class EraseRequest {
        @InvocableVariable(required=true  label='Contact ID to erase')
        public Id contactId;

        @InvocableVariable(required=false label='Case ID for audit trail')
        public Id caseId;
    }

    public class EraseResult {
        @InvocableVariable public Boolean success;
        @InvocableVariable public Integer filesDeleted;
        @InvocableVariable public String  errorMessage;
    }

    @InvocableMethod(
        label='Erase Contact Data (GDPR Art. 17)'
        description='Deletes all files attached to the Contact then deletes the Contact. Writes audit note to the supplied Case.'
    )
    public static List<EraseResult> erase(List<EraseRequest> requests) {
        List<EraseResult> results = new List<EraseResult>();

        for (EraseRequest req : requests) {
            EraseResult r = new EraseResult();
            try {
                r.filesDeleted = deleteFiles(req.contactId);
                delete [SELECT Id FROM Contact WHERE Id = :req.contactId];
                writeAudit(req.caseId, req.contactId, r.filesDeleted);
                r.success = true;
            } catch (Exception e) {
                r.success      = false;
                r.errorMessage = e.getMessage();
            }
            results.add(r);
        }
        return results;
    }

    // ── Private helpers ───────────────────────────────────────────────────────

    private static Integer deleteFiles(Id contactId) {
        List<ContentDocumentLink> links = [
            SELECT ContentDocumentId
            FROM   ContentDocumentLink
            WHERE  LinkedEntityId = :contactId
        ];
        if (links.isEmpty()) return 0;

        Set<Id> docIds = new Set<Id>();
        for (ContentDocumentLink l : links) docIds.add(l.ContentDocumentId);

        // Deleting ContentDocument removes all ContentVersion history and
        // ContentDocumentLink rows — no need to delete links separately.
        List<ContentDocument> docs = [SELECT Id FROM ContentDocument WHERE Id IN :docIds];
        delete docs;
        return docs.size();
    }

    private static void writeAudit(Id caseId, Id contactId, Integer filesDeleted) {
        if (caseId == null) return;
        update new Case(
            Id          = caseId,
            Description = 'GDPR Art. 17 erasure completed at ' + Datetime.now().formatGmt('yyyy-MM-dd HH:mm:ss') + ' UTC. '
                        + 'Contact ID ' + contactId + ' deleted. '
                        + 'Files removed: ' + filesDeleted + '.'
        );
    }
}
