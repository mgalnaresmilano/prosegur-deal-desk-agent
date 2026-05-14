/**
 * Configuration facade for the Deal Desk Agent. Reads policy thresholds,
 * product categories and strategy priorities from Custom Metadata Types so
 * that consumers of this package can tune behavior without touching Apex.
 *
 * All accessors cache the underlying CMT query for the life of the
 * transaction. Tests can override the cached values via the @TestVisible
 * setters at the bottom.
 */
public with sharing class DealDeskConfig {

    private static final String DEFAULT_POLICY = 'Default';

    private static DealDesk_Policy__mdt cachedPolicy;
    private static List<DealDesk_Category__mdt> cachedCategories;
    private static Map<String, Integer> cachedPriorities;

    /**
     * Returns the active policy. Falls back to a hard-coded safe set of
     * defaults if no `Default` record is found, so the analyzer never
     * crashes on a freshly deployed org where the CMT records have not yet
     * been imported.
     */
    public static DealDesk_Policy__mdt getPolicy() {
        if (cachedPolicy != null) {
            return cachedPolicy;
        }
        List<DealDesk_Policy__mdt> rows = [
            SELECT ARR_Discount_Threshold__c, ARR_Recommended_Discount__c,
                   Commission_Payout_Rate__c, Compliance_Threshold_Multiplier__c,
                   Currency_Code__c, Current_Attainment_Percentage__c,
                   Hero_Pricing_Min_Net_Total__c, MRR_Discount_Threshold__c,
                   MRR_Recommended_Discount__c, Margin_Protection_Max_List_Price__c,
                   Max_Recommendations__c, OneTime_Discount_Threshold__c,
                   OneTime_Recommended_Discount__c, Stock_Alignment_Ratio__c,
                   Stock_Field_API_Name__c, Volume_Bonus_Discount__c,
                   Volume_Bonus_Threshold__c
            FROM DealDesk_Policy__mdt
            WHERE DeveloperName = :DEFAULT_POLICY
            LIMIT 1
        ];
        cachedPolicy = rows.isEmpty() ? buildFallbackPolicy() : rows[0];
        return cachedPolicy;
    }

    public static List<DealDesk_Category__mdt> getCategories() {
        if (cachedCategories != null) {
            return cachedCategories;
        }
        cachedCategories = [
            SELECT MasterLabel, DeveloperName, Display_Order__c, Hero_Keywords__c,
                   Is_Hero_Category__c, Keywords__c, Selling_Model_Category__c
            FROM DealDesk_Category__mdt
            ORDER BY Display_Order__c ASC NULLS LAST
        ];
        return cachedCategories;
    }

    public static Map<String, Integer> getStrategyPriorities() {
        if (cachedPriorities != null) {
            return cachedPriorities;
        }
        cachedPriorities = new Map<String, Integer>();
        for (DealDesk_Strategy_Priority__mdt p : [
            SELECT MasterLabel, Priority__c, Active__c
            FROM DealDesk_Strategy_Priority__mdt
            WHERE Active__c = true
        ]) {
            if (p.Priority__c != null) {
                cachedPriorities.put(p.MasterLabel, Integer.valueOf(p.Priority__c));
            }
        }
        if (cachedPriorities.isEmpty()) {
            cachedPriorities = buildFallbackPriorities();
        }
        return cachedPriorities;
    }

    /**
     * Classifies a product into the first matching DealDesk_Category by
     * scanning Keywords__c. Returns the MasterLabel of the matched category
     * or `Other` when no category matches (and `Other` does not have any
     * keywords by default so it acts as a sink).
     */
    public static String classifyProduct(String productName) {
        if (String.isBlank(productName)) {
            return 'Other';
        }
        String lower = productName.toLowerCase();
        for (DealDesk_Category__mdt cat : getCategories()) {
            if (matchesAnyKeyword(lower, cat.Keywords__c)) {
                return cat.MasterLabel;
            }
        }
        return 'Other';
    }

    /**
     * Determines whether a product is a hero SKU within its sub-category.
     * A product is hero when its category is flagged Is_Hero_Category__c
     * OR when its name contains any keyword from the category's
     * Hero_Keywords__c list.
     */
    public static Boolean isHero(String productName, String subCategory) {
        if (String.isBlank(subCategory)) {
            return false;
        }
        for (DealDesk_Category__mdt cat : getCategories()) {
            if (cat.MasterLabel != subCategory) {
                continue;
            }
            if (cat.Is_Hero_Category__c == true) {
                return true;
            }
            if (String.isBlank(productName)) {
                return false;
            }
            return matchesAnyKeyword(productName.toLowerCase(), cat.Hero_Keywords__c);
        }
        return false;
    }

    /**
     * Resolves the revenue category bucket (OneTime / ARR / MRR / Usage)
     * for a quote line. The DealDesk_Category record can hard-code the
     * bucket; setting Selling_Model_Category__c to `Auto` (default) falls
     * back to the underlying ProductSellingModel.SellingModelType.
     */
    public static String resolveRevenueCategory(String subCategory, String sellingModelType) {
        for (DealDesk_Category__mdt cat : getCategories()) {
            if (cat.MasterLabel == subCategory
                && String.isNotBlank(cat.Selling_Model_Category__c)
                && cat.Selling_Model_Category__c != 'Auto') {
                return cat.Selling_Model_Category__c;
            }
        }
        return mapSellingModelType(sellingModelType);
    }

    public static String mapSellingModelType(String sellingModelType) {
        if (String.isBlank(sellingModelType)) {
            return 'OneTime';
        }
        String t = sellingModelType.toLowerCase();
        if (t.contains('term')) {
            return 'ARR';
        }
        if (t.contains('evergreen') || t.contains('subscription')) {
            return 'MRR';
        }
        if (t.contains('usage')) {
            return 'Usage';
        }
        return 'OneTime';
    }

    private static Boolean matchesAnyKeyword(String lowerHaystack, String csvKeywords) {
        if (String.isBlank(csvKeywords)) {
            return false;
        }
        for (String kw : csvKeywords.split(',')) {
            String trimmed = kw.trim().toLowerCase();
            if (String.isBlank(trimmed)) {
                continue;
            }
            if (lowerHaystack.contains(trimmed)) {
                return true;
            }
        }
        return false;
    }

    private static DealDesk_Policy__mdt buildFallbackPolicy() {
        DealDesk_Policy__mdt p = new DealDesk_Policy__mdt();
        p.ARR_Discount_Threshold__c = 15;
        p.MRR_Discount_Threshold__c = 15;
        p.OneTime_Discount_Threshold__c = 5;
        p.ARR_Recommended_Discount__c = 8;
        p.MRR_Recommended_Discount__c = 8;
        p.OneTime_Recommended_Discount__c = 2;
        p.Volume_Bonus_Threshold__c = 5;
        p.Volume_Bonus_Discount__c = 3;
        p.Stock_Alignment_Ratio__c = 0.80;
        p.Commission_Payout_Rate__c = 6.5;
        p.Current_Attainment_Percentage__c = 62;
        p.Max_Recommendations__c = 6;
        p.Hero_Pricing_Min_Net_Total__c = 40;
        p.Margin_Protection_Max_List_Price__c = 15;
        p.Compliance_Threshold_Multiplier__c = 2;
        p.Currency_Code__c = 'EUR';
        return p;
    }

    private static Map<String, Integer> buildFallbackPriorities() {
        return new Map<String, Integer>{
            'Churn Mitigation' => 1,
            'Loyalty Retention' => 2,
            'Segmentation Match' => 3,
            'Lifetime Value Optimization' => 4,
            'Industry Benchmark Match' => 5,
            'Bundle Retention' => 6,
            'Margin Floor' => 7,
            'Compliance Approval Avoidance' => 8
        };
    }

    @TestVisible
    private static void overridePolicy(DealDesk_Policy__mdt policy) {
        cachedPolicy = policy;
    }

    @TestVisible
    private static void overrideCategories(List<DealDesk_Category__mdt> categories) {
        cachedCategories = categories;
    }

    @TestVisible
    private static void overridePriorities(Map<String, Integer> priorities) {
        cachedPriorities = priorities;
    }

    @TestVisible
    private static void clearCaches() {
        cachedPolicy = null;
        cachedCategories = null;
        cachedPriorities = null;
    }
}
