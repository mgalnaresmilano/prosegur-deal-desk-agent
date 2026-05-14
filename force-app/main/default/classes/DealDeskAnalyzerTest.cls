/**
 * Tests for the Prosegur Deal Desk Analyzer. The test fixtures use realistic
 * security-product names matching the keywords seeded in DealDesk_Category__mdt
 * (Alarmas, Cámaras, Sensores, Servicios, Comunicación, Bundle), so the
 * recommendation engine produces meaningful recommendations on a fresh deploy.
 */
@IsTest
private class DealDeskAnalyzerTest {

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
            Name = 'Empresa Churn ES Test',
            Industry = 'Security',
            NumberOfEmployees = 25,
            AnnualRevenue = 850000
        );
        insert acc;

        Opportunity opp = new Opportunity(
            Name = 'Deal Desk Test Opp',
            AccountId = acc.Id,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30)
        );
        insert opp;

        Id stdPbId = Test.getStandardPricebookId();

        List<Product2> products = new List<Product2>{
            new Product2(Name = 'Alarma Negocios PRO',  IsActive = true, ProductCode = 'ALA-PRO'),
            new Product2(Name = 'Cámara IP DOMO 360',   IsActive = true, ProductCode = 'CAM-360'),
            new Product2(Name = 'Panel de Comunicación', IsActive = true, ProductCode = 'COM-001'),
            new Product2(Name = 'Servicio Acuda',       IsActive = true, ProductCode = 'SVC-001'),
            new Product2(Name = 'Pack MPA Llaves',      IsActive = true, ProductCode = 'ACC-001'),
            new Product2(Name = 'Placa Disuasoria',     IsActive = true, ProductCode = 'SEN-001')
        };
        insert products;

        List<PricebookEntry> pbes = new List<PricebookEntry>();
        Decimal[] prices = new Decimal[]{ 51.90, 4.13, 75.00, 7.00, 6.00, 15.00 };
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
            Name = 'Intercambiar presupuesto',
            OpportunityId = opp.Id,
            Pricebook2Id = stdPbId,
            Status = 'Draft'
        );
        insert q;

        List<QuoteLineItem> qlis = new List<QuoteLineItem>();
        Decimal[] quantities = new Decimal[]{ 1, 2, 1, 1, 1, 1 };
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
    static void testAnalyzeQuoteProducesProsegurRecommendations() {
        Quote q = [SELECT Id FROM Quote WHERE Name = 'Intercambiar presupuesto' LIMIT 1];
        applyLineDiscount(q.Id, 12);

        DealDeskAnalyzer.ActionRequest req = new DealDeskAnalyzer.ActionRequest();
        req.quoteId = q.Id;

        Test.startTest();
        List<DealDeskAnalyzer.ActionResult> results = DealDeskAnalyzer.analyzeQuote(
            new List<DealDeskAnalyzer.ActionRequest>{ req }
        );
        Test.stopTest();

        System.assertEquals(1, results.size(), 'Una sola respuesta esperada');
        String analysis = results[0].analysisResult;
        System.assert(analysis.contains('Perfil del cliente'),
            'El resumen debe incluir el perfil del cliente');
        System.assert(analysis.contains('Segmento'),
            'El resumen debe mencionar el segmento');
        System.assert(analysis.contains('Benchmark sector'),
            'El resumen debe incluir el benchmark del sector');
        System.assert(analysis.contains('Impacto en comisión'),
            'El resumen debe incluir el impacto en comisión');
        System.assert(analysis.contains('Deal Desk Optimizer'),
            'El resumen debe mencionar el tab Deal Desk Optimizer');

        List<DealDesk_Recommendation__c> recs = [
            SELECT Id, Category__c, Sub_Category__c, Strategy__c, Reason__c,
                   Current_Discount__c, Recommended_Discount__c,
                   Net_Increase__c, Applied__c, Product_Name__c,
                   Account_Tenure_Months__c, Customer_Segment__c,
                   Historical_Discount_Avg__c, Industry_Benchmark_Discount__c,
                   Similar_Customers_Count__c, Confidence_Score__c,
                   Margin_After_Discount__c, Recommendation_Source__c
            FROM DealDesk_Recommendation__c
            WHERE Quote__c = :q.Id
        ];
        System.assert(!recs.isEmpty(), 'El analyzer debe crear recomendaciones');
        Integer maxRecs = Integer.valueOf(DealDeskConfig.getPolicy().Max_Recommendations__c);
        System.assert(recs.size() <= maxRecs,
            'No debe superar Max_Recommendations__c');

        Set<String> strategies = new Set<String>();
        for (DealDesk_Recommendation__c rec : recs) {
            System.assertEquals(false, rec.Applied__c, 'No deben estar aplicadas todavía');
            System.assert(String.isNotBlank(rec.Strategy__c), 'Strategy obligatoria');
            System.assert(String.isNotBlank(rec.Reason__c), 'Reason obligatoria');
            System.assert(String.isNotBlank(rec.Customer_Segment__c),
                'Customer Segment debe estar poblado en cada recomendación');
            System.assertNotEquals(null, rec.Confidence_Score__c,
                'Confidence Score debe estar poblado');
            System.assertNotEquals(null, rec.Industry_Benchmark_Discount__c,
                'Industry Benchmark debe estar poblado');
            System.assertNotEquals(null, rec.Account_Tenure_Months__c,
                'Tenure debe estar poblado');
            System.assert(String.isNotBlank(rec.Recommendation_Source__c),
                'Recommendation Source debe estar poblado');
            strategies.add(rec.Strategy__c);
        }
        System.assert(strategies.size() >= 2,
            'El motor multi-estrategia debe producir al menos 2 estrategias');

        Set<String> validStrategies = new Set<String>{
            'Churn Mitigation', 'Loyalty Retention', 'Segmentation Match',
            'Lifetime Value Optimization', 'Industry Benchmark Match',
            'Bundle Retention', 'Margin Floor', 'Compliance Approval Avoidance'
        };
        for (String s : strategies) {
            System.assert(validStrategies.contains(s),
                'Estrategia desconocida: ' + s);
        }

        Quote updatedQuote = [
            SELECT DealDesk_OneTime_Comments__c, DealDesk_MRR_Comments__c,
                   DealDesk_Commission_Comments__c
            FROM Quote WHERE Id = :q.Id
        ];
        System.assert(String.isNotBlank(updatedQuote.DealDesk_Commission_Comments__c),
            'Commission comments deben estar poblados');
    }

    @IsTest
    static void testAnalyzeQuoteProducesRecommendationsWithoutDiscount() {
        Quote q = [SELECT Id FROM Quote WHERE Name = 'Intercambiar presupuesto' LIMIT 1];

        DealDeskAnalyzer.ActionRequest req = new DealDeskAnalyzer.ActionRequest();
        req.quoteId = q.Id;

        Test.startTest();
        DealDeskAnalyzer.analyzeQuote(new List<DealDeskAnalyzer.ActionRequest>{ req });
        Test.stopTest();

        Integer recCount = [SELECT COUNT() FROM DealDesk_Recommendation__c WHERE Quote__c = :q.Id];
        System.assert(recCount > 0,
            'Debe crear recomendaciones de retención incluso sin descuento previo '
            + '(Segmentation Match, Bundle Retention, Industry Benchmark Match...).');
    }

    @IsTest
    static void testAnalyzeQuoteNoId() {
        Test.startTest();
        List<DealDeskAnalyzer.ActionResult> results = DealDeskAnalyzer.analyzeQuote(
            new List<DealDeskAnalyzer.ActionRequest>()
        );
        Test.stopTest();

        System.assertEquals(1, results.size());
        System.assert(results[0].analysisResult.contains('Error'),
            'Debe devolver error si no se pasa Quote Id');
    }

    @IsTest
    static void testAnalyzeQuoteWithNoLines() {
        Account acc = new Account(Name = 'Empty Account', Industry = 'Security');
        insert acc;
        Opportunity opp = new Opportunity(
            Name = 'Empty Opp',
            AccountId = acc.Id,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30)
        );
        insert opp;
        Quote q = new Quote(
            Name = 'Empty Quote',
            OpportunityId = opp.Id,
            Pricebook2Id = Test.getStandardPricebookId(),
            Status = 'Draft'
        );
        insert q;

        DealDeskAnalyzer.ActionRequest req = new DealDeskAnalyzer.ActionRequest();
        req.quoteId = q.Id;

        Test.startTest();
        List<DealDeskAnalyzer.ActionResult> results = DealDeskAnalyzer.analyzeQuote(
            new List<DealDeskAnalyzer.ActionRequest>{ req }
        );
        Test.stopTest();

        System.assert(results[0].analysisResult.contains('No se han encontrado líneas'),
            'Debe avisar de presupuesto vacío');
    }

    @IsTest
    static void testReanalyzeClearsOldRecommendations() {
        Quote q = [SELECT Id FROM Quote WHERE Name = 'Intercambiar presupuesto' LIMIT 1];
        applyLineDiscount(q.Id, 5);

        DealDeskAnalyzer.ActionRequest req = new DealDeskAnalyzer.ActionRequest();
        req.quoteId = q.Id;

        DealDeskAnalyzer.analyzeQuote(new List<DealDeskAnalyzer.ActionRequest>{ req });
        Integer firstRunCount = [SELECT COUNT() FROM DealDesk_Recommendation__c WHERE Quote__c = :q.Id];

        Test.startTest();
        DealDeskAnalyzer.analyzeQuote(new List<DealDeskAnalyzer.ActionRequest>{ req });
        Test.stopTest();

        Integer secondRunCount = [SELECT COUNT() FROM DealDesk_Recommendation__c WHERE Quote__c = :q.Id];
        System.assertEquals(firstRunCount, secondRunCount,
            'Re-análisis debe reemplazar, no duplicar');
    }
}
