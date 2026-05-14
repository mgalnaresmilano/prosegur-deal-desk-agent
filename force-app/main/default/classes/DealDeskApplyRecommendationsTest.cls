@IsTest
private class DealDeskApplyRecommendationsTest {

    private static void applyLineDiscount(Id quoteId, Decimal pct) {
        List<QuoteLineItem> qlis = [SELECT Id FROM QuoteLineItem WHERE QuoteId = :quoteId];
        for (QuoteLineItem qli : qlis) {
            qli.Discount = pct;
        }
        update qlis;
    }

    @TestSetup
    static void setup() {
        Account acc = new Account(
            Name = 'Apply Test Account',
            Industry = 'Security',
            NumberOfEmployees = 20,
            AnnualRevenue = 600000
        );
        insert acc;
        Opportunity opp = new Opportunity(
            Name = 'Apply Test Opp',
            AccountId = acc.Id,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30)
        );
        insert opp;

        Id stdPbId = Test.getStandardPricebookId();
        List<Product2> products = new List<Product2>{
            new Product2(Name = 'Alarma Negocios PRO',  IsActive = true, ProductCode = 'AP-001'),
            new Product2(Name = 'Cámara IP DOMO',       IsActive = true, ProductCode = 'AP-002'),
            new Product2(Name = 'Servicio Acuda',       IsActive = true, ProductCode = 'AP-003'),
            new Product2(Name = 'Pack MPA',             IsActive = true, ProductCode = 'AP-004')
        };
        insert products;

        List<PricebookEntry> pbes = new List<PricebookEntry>();
        Decimal[] prices = new Decimal[]{ 51.90, 4.13, 7.00, 6.00 };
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
            Name = 'Apply Test Quote',
            OpportunityId = opp.Id,
            Pricebook2Id = stdPbId,
            Status = 'Draft'
        );
        insert q;

        List<QuoteLineItem> qlis = new List<QuoteLineItem>();
        Decimal[] quantities = new Decimal[]{ 1, 2, 1, 1 };
        for (Integer i = 0; i < products.size(); i++) {
            qlis.add(new QuoteLineItem(
                QuoteId = q.Id,
                PricebookEntryId = pbes[i].Id,
                Quantity = quantities[i],
                UnitPrice = pbes[i].UnitPrice,
                Discount = 0
            ));
        }
        insert qlis;
    }

    @IsTest
    static void testApplyRecommendations() {
        Quote q = [SELECT Id FROM Quote WHERE Name = 'Apply Test Quote' LIMIT 1];
        applyLineDiscount(q.Id, 12);

        DealDeskAnalyzer.ActionRequest analyzeReq = new DealDeskAnalyzer.ActionRequest();
        analyzeReq.quoteId = q.Id;
        DealDeskAnalyzer.analyzeQuote(new List<DealDeskAnalyzer.ActionRequest>{ analyzeReq });

        List<DealDesk_Recommendation__c> recsBefore = [
            SELECT Id, Applied__c FROM DealDesk_Recommendation__c WHERE Quote__c = :q.Id
        ];
        System.assert(!recsBefore.isEmpty(), 'Debe haber recomendaciones antes del apply');

        DealDeskApplyRecommendations.ActionRequest applyReq = new DealDeskApplyRecommendations.ActionRequest();
        applyReq.quoteId = q.Id;

        Test.startTest();
        List<DealDeskApplyRecommendations.ActionResult> results =
            DealDeskApplyRecommendations.applyRecommendations(
                new List<DealDeskApplyRecommendations.ActionRequest>{ applyReq }
            );
        Test.stopTest();

        System.assertEquals(1, results.size());
        System.assert(results[0].confirmationMessage.contains('He aplicado'),
            'Debe confirmar el apply en español');
        System.assert(results[0].confirmationMessage.contains('Líneas actualizadas'),
            'Debe reportar líneas actualizadas');

        Integer appliedCount = [
            SELECT COUNT() FROM DealDesk_Recommendation__c
            WHERE Quote__c = :q.Id AND Applied__c = true
        ];
        System.assertEquals(recsBefore.size(), appliedCount,
            'Todas las recomendaciones deben quedar marcadas como aplicadas');
    }

    @IsTest
    static void testApplyOneRecommendation() {
        Quote q = [SELECT Id FROM Quote WHERE Name = 'Apply Test Quote' LIMIT 1];
        applyLineDiscount(q.Id, 12);

        DealDeskAnalyzer.ActionRequest req = new DealDeskAnalyzer.ActionRequest();
        req.quoteId = q.Id;
        DealDeskAnalyzer.analyzeQuote(new List<DealDeskAnalyzer.ActionRequest>{ req });

        List<DealDesk_Recommendation__c> recs = [
            SELECT Id, QuoteLineItemId__c, Recommended_Discount__c
            FROM DealDesk_Recommendation__c WHERE Quote__c = :q.Id
            LIMIT 1
        ];
        System.assert(!recs.isEmpty());

        Test.startTest();
        Boolean ok = DealDeskApplyRecommendations.applyOne(recs[0].Id);
        Test.stopTest();

        System.assertEquals(true, ok, 'applyOne debe devolver true');

        DealDesk_Recommendation__c afterRec = [
            SELECT Applied__c FROM DealDesk_Recommendation__c WHERE Id = :recs[0].Id
        ];
        System.assertEquals(true, afterRec.Applied__c,
            'La recomendación debe quedar marcada como aplicada');
    }

    @IsTest
    static void testApplyOneInvalidId() {
        Test.startTest();
        Boolean ok = DealDeskApplyRecommendations.applyOne(null);
        Test.stopTest();
        System.assertEquals(false, ok);
    }

    @IsTest
    static void testApplyRecommendationsNoId() {
        Test.startTest();
        List<DealDeskApplyRecommendations.ActionResult> results =
            DealDeskApplyRecommendations.applyRecommendations(
                new List<DealDeskApplyRecommendations.ActionRequest>()
            );
        Test.stopTest();

        System.assertEquals(1, results.size());
        System.assert(results[0].confirmationMessage.contains('Error'),
            'Debe devolver error si no hay Quote Id');
    }

    @IsTest
    static void testApplyRecommendationsNoPending() {
        Quote q = [SELECT Id FROM Quote WHERE Name = 'Apply Test Quote' LIMIT 1];

        DealDeskApplyRecommendations.ActionRequest req = new DealDeskApplyRecommendations.ActionRequest();
        req.quoteId = q.Id;

        Test.startTest();
        List<DealDeskApplyRecommendations.ActionResult> results =
            DealDeskApplyRecommendations.applyRecommendations(
                new List<DealDeskApplyRecommendations.ActionRequest>{ req }
            );
        Test.stopTest();

        System.assertEquals(1, results.size());
        System.assert(results[0].confirmationMessage.contains('Líneas actualizadas: 0'),
            'Debe indicar 0 líneas actualizadas si no hay recomendaciones');
    }
}
