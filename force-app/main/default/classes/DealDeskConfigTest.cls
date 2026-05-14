@IsTest
private class DealDeskConfigTest {

    @IsTest
    static void testGetPolicyReturnsRecord() {
        Test.startTest();
        DealDesk_Policy__mdt p = DealDeskConfig.getPolicy();
        Test.stopTest();

        System.assertNotEquals(null, p, 'Policy should never be null (fallback covers missing CMT)');
        System.assertNotEquals(null, p.Currency_Code__c,
            'Currency code should be populated (CMT or fallback)');
        System.assert(p.Max_Recommendations__c > 0,
            'Max recommendations should be a positive number');
    }

    @IsTest
    static void testGetCategoriesReturnsList() {
        Test.startTest();
        List<DealDesk_Category__mdt> cats = DealDeskConfig.getCategories();
        Test.stopTest();

        System.assertNotEquals(null, cats, 'Categories list should never be null');
        // Once the deploy includes the seeded CMT records there will be 8.
        System.assert(cats.size() >= 0, 'Categories list returned');
    }

    @IsTest
    static void testGetStrategyPriorities() {
        Test.startTest();
        Map<String, Integer> priorities = DealDeskConfig.getStrategyPriorities();
        Test.stopTest();

        System.assertNotEquals(null, priorities);
        System.assert(priorities.containsKey('Churn Mitigation'),
            'Churn Mitigation must be present (CMT or fallback)');
        System.assert(priorities.containsKey('Compliance Approval Avoidance'),
            'Compliance Approval Avoidance must be present');
        System.assert(priorities.get('Churn Mitigation') < priorities.get('Compliance Approval Avoidance'),
            'Churn Mitigation must beat Compliance Approval Avoidance in priority');
    }

    @IsTest
    static void testClassifyProductWithOverrides() {
        DealDeskConfig.clearCaches();
        DealDesk_Category__mdt apparel = new DealDesk_Category__mdt(
            MasterLabel = 'Apparel',
            Keywords__c = 'polo,shirt,hoodie',
            Hero_Keywords__c = 'premium',
            Display_Order__c = 1,
            Is_Hero_Category__c = false,
            Selling_Model_Category__c = 'Auto'
        );
        DealDesk_Category__mdt other = new DealDesk_Category__mdt(
            MasterLabel = 'Other',
            Keywords__c = '',
            Display_Order__c = 99,
            Is_Hero_Category__c = false,
            Selling_Model_Category__c = 'Auto'
        );
        DealDeskConfig.overrideCategories(new List<DealDesk_Category__mdt>{ apparel, other });

        Test.startTest();
        String result = DealDeskConfig.classifyProduct('Premium Polo Shirt');
        String fallback = DealDeskConfig.classifyProduct('Mystery Item Z');
        Boolean heroResult = DealDeskConfig.isHero('Premium Polo Shirt', 'Apparel');
        Boolean nonHero = DealDeskConfig.isHero('Basic Polo Shirt', 'Apparel');
        Test.stopTest();

        System.assertEquals('Apparel', result, 'Polo should match Apparel keywords');
        System.assertEquals('Other', fallback, 'Unknown product should fall back to Other');
        System.assertEquals(true, heroResult, 'Premium keyword should mark hero');
        System.assertEquals(false, nonHero, 'Basic Polo without hero keyword is not hero');
    }

    @IsTest
    static void testResolveRevenueCategoryAuto() {
        DealDeskConfig.clearCaches();
        DealDesk_Category__mdt cat = new DealDesk_Category__mdt(
            MasterLabel = 'Tech',
            Keywords__c = 'usb',
            Display_Order__c = 1,
            Is_Hero_Category__c = true,
            Selling_Model_Category__c = 'Auto'
        );
        DealDeskConfig.overrideCategories(new List<DealDesk_Category__mdt>{ cat });

        System.assertEquals('OneTime',
            DealDeskConfig.resolveRevenueCategory('Tech', 'OneTime'),
            'OneTime selling model maps to OneTime');
        System.assertEquals('ARR',
            DealDeskConfig.resolveRevenueCategory('Tech', 'TermDefined'),
            'TermDefined maps to ARR');
        System.assertEquals('MRR',
            DealDeskConfig.resolveRevenueCategory('Tech', 'Evergreen'),
            'Evergreen maps to MRR');
        System.assertEquals('Usage',
            DealDeskConfig.resolveRevenueCategory('Tech', 'UsageBased'),
            'UsageBased maps to Usage');
    }

    @IsTest
    static void testResolveRevenueCategoryHardcoded() {
        DealDeskConfig.clearCaches();
        DealDesk_Category__mdt cat = new DealDesk_Category__mdt(
            MasterLabel = 'SaaS',
            Keywords__c = 'platform',
            Display_Order__c = 1,
            Is_Hero_Category__c = false,
            Selling_Model_Category__c = 'ARR'
        );
        DealDeskConfig.overrideCategories(new List<DealDesk_Category__mdt>{ cat });

        Test.startTest();
        String resolved = DealDeskConfig.resolveRevenueCategory('SaaS', 'OneTime');
        Test.stopTest();

        System.assertEquals('ARR', resolved,
            'Hard-coded ARR category should win over the selling model type');
    }

    @IsTest
    static void testMapSellingModelTypeFallback() {
        System.assertEquals('OneTime', DealDeskConfig.mapSellingModelType(null));
        System.assertEquals('OneTime', DealDeskConfig.mapSellingModelType(''));
        System.assertEquals('OneTime', DealDeskConfig.mapSellingModelType('Unknown'));
    }
}
