/**
 * Tests for the @AuraEnabled controller used by the dealDeskOptimizer LWC.
 * Covers happy-path getters and apply paths plus null-safety edge cases.
 */
@IsTest
private class DealDeskRecommendationsControllerTest {

    @TestSetup
    static void setup() {
        Account acc = new Account(
            Name = 'Controller Test Account',
            Industry = 'Security',
            NumberOfEmployees = 18,
            AnnualRevenue = 500000
        );
        insert acc;
        Opportunity opp = new Opportunity(
            Name = 'Controller Test Opp',
            AccountId = acc.Id,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30)
        );
        insert opp;

        Id stdPbId = Test.getStandardPricebookId();
        List<Product2> products = new List<Product2>{
            new Product2(Name = 'Alarma Negocios PRO', IsActive = true, ProductCode = 'CTRL-001'),
            new Product2(Name = 'Cámara IP DOMO',      IsActive = true, ProductCode = 'CTRL-002')
        };
        insert products;

        List<PricebookEntry> pbes = new List<PricebookEntry>();
        Decimal[] prices = new Decimal[]{ 51.90, 4.13 };
        for (Integer i = 0; i < products.size(); i++) {
            pbes.add(new PricebookEntry(
                Pricebook2Id = stdPbId,
                Product2Id = products[i].Id,
                UnitPrice = prices[i],
                IsActive = true
            ));
        }
        insert pbes;

        Quote q = new Quote(
            Name = 'Controller Test Quote',
            OpportunityId = opp.Id,
            Pricebook2Id = stdPbId,
            Status = 'Draft'
        );
        insert q;

        List<QuoteLineItem> qlis = new List<QuoteLineItem>();
        Decimal[] quantities = new Decimal[]{ 1, 2 };
        for (Integer i = 0; i < products.size(); i++) {
            qlis.add(new QuoteLineItem(
                QuoteId = q.Id,
                PricebookEntryId = pbes[i].Id,
                Quantity = quantities[i],
                UnitPrice = pbes[i].UnitPrice,
                Discount = 12
            ));
        }
        insert qlis;
    }

    private static Id quoteId() {
        return [SELECT Id FROM Quote WHERE Name = 'Controller Test Quote' LIMIT 1].Id;
    }

    private static void generateRecommendations(Id qid) {
        DealDeskAnalyzer.ActionRequest req = new DealDeskAnalyzer.ActionRequest();
        req.quoteId = qid;
        DealDeskAnalyzer.analyzeQuote(new List<DealDeskAnalyzer.ActionRequest>{ req });
    }

    @IsTest
    static void testGetRecommendationsReturnsEnrichedFields() {
        Id qid = quoteId();
        generateRecommendations(qid);

        Test.startTest();
        List<DealDesk_Recommendation__c> recs =
            DealDeskRecommendationsController.getRecommendations(qid);
        Test.stopTest();

        System.assert(!recs.isEmpty(), 'Debe devolver recomendaciones');
        for (DealDesk_Recommendation__c r : recs) {
            System.assert(String.isNotBlank(r.Strategy__c));
            System.assertNotEquals(null, r.Customer_Segment__c,
                'Customer Segment debe llegar al LWC');
            System.assertNotEquals(null, r.Industry_Benchmark_Discount__c,
                'Industry Benchmark debe llegar al LWC');
            System.assertNotEquals(null, r.Confidence_Score__c,
                'Confidence debe llegar al LWC');
        }
    }

    @IsTest
    static void testGetRecommendationsWithNullId() {
        Test.startTest();
        List<DealDesk_Recommendation__c> recs =
            DealDeskRecommendationsController.getRecommendations(null);
        Test.stopTest();

        System.assertEquals(0, recs.size(),
            'Devolver lista vacía si el id es null');
    }

    @IsTest
    static void testGetQuoteSummary() {
        Id qid = quoteId();
        generateRecommendations(qid);

        Test.startTest();
        DealDeskRecommendationsController.QuoteSummary summary =
            DealDeskRecommendationsController.getQuoteSummary(qid);
        Test.stopTest();

        System.assertNotEquals(null, summary);
        System.assert(summary.recommendationCount > 0,
            'El summary debe reportar al menos una recomendación');
        System.assertEquals('Controller Test Account', summary.accountName);
    }

    @IsTest
    static void testGetQuoteSummaryNull() {
        Test.startTest();
        DealDeskRecommendationsController.QuoteSummary s =
            DealDeskRecommendationsController.getQuoteSummary(null);
        Test.stopTest();

        System.assertNotEquals(null, s);
        System.assertEquals(0, s.recommendationCount);
    }

    @IsTest
    static void testApplyOneAndApplyAll() {
        Id qid = quoteId();
        generateRecommendations(qid);

        List<DealDesk_Recommendation__c> recs = [
            SELECT Id FROM DealDesk_Recommendation__c WHERE Quote__c = :qid LIMIT 2
        ];
        System.assert(recs.size() >= 1);

        Test.startTest();
        Boolean ok = DealDeskRecommendationsController.applyOne(recs[0].Id);
        DealDeskRecommendationsController.ApplyAllResult res =
            DealDeskRecommendationsController.applyAll(qid);
        Test.stopTest();

        System.assertEquals(true, ok, 'applyOne debe retornar true');
        System.assert(res.appliedCount >= 0,
            'applyAll debe devolver un contador no negativo');
    }

    @IsTest
    static void testApplyOneWithNullThrows() {
        Boolean threw = false;
        try {
            DealDeskRecommendationsController.applyOne(null);
        } catch (AuraHandledException e) {
            threw = true;
        }
        System.assertEquals(true, threw,
            'applyOne(null) debe lanzar AuraHandledException');
    }

    @IsTest
    static void testApplyAllWithNullThrows() {
        Boolean threw = false;
        try {
            DealDeskRecommendationsController.applyAll(null);
        } catch (AuraHandledException e) {
            threw = true;
        }
        System.assertEquals(true, threw,
            'applyAll(null) debe lanzar AuraHandledException');
    }

    @IsTest
    static void testScoreQuoteRoundTrip() {
        Id qid = quoteId();
        Test.startTest();
        String summary = DealDeskRecommendationsController.scoreQuote(qid);
        Test.stopTest();

        System.assert(String.isNotBlank(summary), 'scoreQuote debe devolver texto');
        System.assert(summary.contains('Perfil del cliente'),
            'El texto debe incluir el perfil del cliente en español');
    }

    @IsTest
    static void testScoreQuoteWithNullThrows() {
        Boolean threw = false;
        try {
            DealDeskRecommendationsController.scoreQuote(null);
        } catch (AuraHandledException e) {
            threw = true;
        }
        System.assertEquals(true, threw);
    }
}
