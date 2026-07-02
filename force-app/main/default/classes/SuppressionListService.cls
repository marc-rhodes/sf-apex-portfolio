/**
 * SuppressionListService
 *
 * Shared, cache-aware service for checking whether an email address or domain
 * is on the organisation's suppression list. Consumed by outreach invocables,
 * webhook receivers, and lead flows to enforce a single suppression authority
 * across every send path — no caller reimplements the lookup logic.
 *
 * Patterns demonstrated:
 *   - Service layer with no UI coupling (pure Apex, no @AuraEnabled)
 *   - Custom Metadata as the data source: deployable, no DML, readable
 *     by guest users in Experience Cloud, and survives sandbox refreshes
 *   - Static cache: first call within a transaction queries once; every
 *     subsequent call in the same transaction pays zero SOQL
 *   - SuppressionSets as a typed value object — callers receive one object,
 *     not two loose Sets, making the API harder to misuse
 *   - Domain extraction centralised here so all callers normalise identically
 *     (no diverging logic between email-domain and website-domain parsing)
 */
public with sharing class SuppressionListService {

    public class SuppressionSets {
        public final Set<String> domains;
        public final Set<String> emails;

        @TestVisible
        SuppressionSets(Set<String> domains, Set<String> emails) {
            this.domains = domains;
            this.emails  = emails;
        }

        public Boolean isEmpty() {
            return domains.isEmpty() && emails.isEmpty();
        }
    }

    private static SuppressionSets cachedSets;

    /** Returns the active suppression sets, loading from Custom Metadata once per transaction. */
    public static SuppressionSets activeEntries() {
        if (cachedSets != null) return cachedSets;

        Set<String> domains = new Set<String>();
        Set<String> emails  = new Set<String>();

        for (Suppression_Entry__mdt entry : [
            SELECT Domain_Key__c, Email_Key__c
            FROM   Suppression_Entry__mdt
            WHERE  Is_Active__c = true
        ]) {
            if (String.isNotBlank(entry.Domain_Key__c)) domains.add(entry.Domain_Key__c.toLowerCase());
            if (String.isNotBlank(entry.Email_Key__c))  emails.add(entry.Email_Key__c.toLowerCase());
        }

        cachedSets = new SuppressionSets(domains, emails);
        return cachedSets;
    }

    /** Returns true if the email address itself or its domain is suppressed. */
    public static Boolean isSuppressed(String email, SuppressionSets sets) {
        if (String.isBlank(email) || sets.isEmpty()) return false;
        String norm = email.toLowerCase().trim();
        if (sets.emails.contains(norm)) return true;
        String domain = domainFromEmail(norm);
        return domain != null && sets.domains.contains(domain);
    }

    /** Extracts the domain portion of an email address ('user@domain.com' → 'domain.com'). */
    public static String domainFromEmail(String email) {
        if (String.isBlank(email) || !email.contains('@')) return null;
        return email.substringAfter('@').trim();
    }

    /**
     * Extracts a bare domain from a website URL, stripping scheme and www.
     * 'https://www.example.com/careers' → 'example.com'
     */
    public static String domainFromWebsite(String website) {
        if (String.isBlank(website)) return null;
        String s = website.toLowerCase()
                          .removeStart('https://')
                          .removeStart('http://')
                          .removeStart('www.');
        Integer slash = s.indexOf('/');
        return (slash > 0 ? s.left(slash) : s).trim();
    }

    @TestVisible static void clearCache() { cachedSets = null; }
}
