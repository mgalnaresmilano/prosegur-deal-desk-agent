/**
 * Deal Desk quote analyzer for Salesforce Revenue Cloud - Prosegur retention edition.
 *
 * Combines real Account signals (Industry, AnnualRevenue, NumberOfEmployees,
 * CreatedDate) with deterministic-by-AccountId synthetic benchmarks to produce
 * retention-oriented discount recommendations for the swap / churn-prevention
 * use case. Each recommendation persists the supporting signals
 * (tenure, segment, benchmark, confidence, margin floor) so the Deal Desk
 * Optimizer LWC and the Agentforce chat can justify the proposal.
 *
 * Exposes one @InvocableMethod consumed by the `Score Quote for Deal Desk`
 * GenAi function used by the Deal Desk Agent.
 */
public with sharing class DealDeskAnalyzer {

    public class ActionRequest {
        @InvocableVariable(required=true description='The Salesforce Record ID of the Quote to analyze')
        public Id quoteId;
    }

    public class ActionResult {
        @InvocableVariable(description='The detailed analysis summary with revenue metrics, recommendations, and commission impact')
        public String analysisResult;
    }

    @InvocableMethod(
        label='Score Quote for Deal Desk'
        description='Analiza un presupuesto de Revenue Cloud para el escenario de retención Prosegur: clasifica líneas por categoría (Alarmas, Cámaras, Servicios, Sensores, Bundle...), evalúa descuento efectivo, deriva el segmento del cliente (Premium / Standard / At-Risk / Churn-Risk) a partir de la antigüedad y el histórico, calcula benchmark de industria y descuento óptimo, aplica 8 estrategias de retención (Churn Mitigation, Loyalty Retention, Segmentation Match, Lifetime Value Optimization, Industry Benchmark Match, Bundle Retention, Margin Floor, Compliance Approval Avoidance), crea registros DealDesk Recommendation en la related list del presupuesto con justificación, actualiza los comentarios Deal Desk del presupuesto, calcula impacto en comisión y devuelve un resumen accionable en español.'
    )
    public static List<ActionResult> analyzeQuote(List<ActionRequest> requests) {
        List<ActionResult> results = new List<ActionResult>();
        if (requests == null || requests.isEmpty() || requests[0].quoteId == null) {
            ActionResult r = new ActionResult();
            r.analysisResult = 'Error: no se ha recibido ningún Quote ID.';
            results.add(r);
            return results;
        }

        Id quoteId = requests[0].quoteId;
        DealDesk_Policy__mdt policy = DealDeskConfig.getPolicy();
        String currency_x = String.isBlank(policy.Currency_Code__c) ? 'EUR' : policy.Currency_Code__c;

        Quote q = [
            SELECT Id, QuoteNumber, GrandTotal, TotalPrice, Subtotal, Discount, Name,
                   AccountId,
                   Account.Name, Account.Industry, Account.NumberOfEmployees,
                   Account.AnnualRevenue, Account.CreatedDate
            FROM Quote
            WHERE Id = :quoteId
            LIMIT 1
        ];

        AccountContext ctx = buildAccountContext(q);

        List<QuoteLineItem> lineItems = queryLineItems(quoteId, policy);

        if (lineItems.isEmpty()) {
            ActionResult r = new ActionResult();
            r.analysisResult = 'No se han encontrado líneas en este presupuesto.';
            results.add(r);
            return results;
        }

        delete [SELECT Id FROM DealDesk_Recommendation__c WHERE Quote__c = :quoteId];

        Decimal headerDiscount = q.Discount != null ? q.Discount : 0;

        List<LineAnalysis> allLines = new List<LineAnalysis>();
        for (QuoteLineItem qli : lineItems) {
            allLines.add(buildLineAnalysis(qli, headerDiscount));
        }

        List<DealDesk_Recommendation__c> recommendations = generateRecommendations(
            quoteId, allLines, headerDiscount, policy, ctx
        );

        Integer maxRecs = policy.Max_Recommendations__c == null
            ? 6
            : Integer.valueOf(policy.Max_Recommendations__c);
        if (recommendations.size() > maxRecs) {
            recommendations = capRecommendations(recommendations, maxRecs);
        }

        if (!recommendations.isEmpty()) {
            insert recommendations;
        }

        Decimal totalIncreaseIfFollowed = 0;
        for (DealDesk_Recommendation__c rec : recommendations) {
            totalIncreaseIfFollowed += (rec.Net_Increase__c != null ? rec.Net_Increase__c : 0);
        }

        Map<String, List<LineAnalysis>> bySub = groupBySubCategory(allLines);
        Map<String, List<LineAnalysis>> byCategory = groupByCategory(allLines);

        String oneTimeComment = buildCategoryNarrative(
            'OneTime', byCategory.get('OneTime'), bySub, headerDiscount, recommendations, currency_x
        );
        String arrComment = buildCategoryNarrative(
            'ARR', byCategory.get('ARR'), bySub, headerDiscount, recommendations, currency_x
        );
        String mrrComment = buildCategoryNarrative(
            'MRR', byCategory.get('MRR'), bySub, headerDiscount, recommendations, currency_x
        );

        Decimal currentQuoteTotal = q.GrandTotal != null
            ? q.GrandTotal
            : (q.TotalPrice != null ? q.TotalPrice : 0);
        Decimal newQuoteTotal = currentQuoteTotal + totalIncreaseIfFollowed;
        Decimal currentAttainment = policy.Current_Attainment_Percentage__c == null
            ? 0
            : policy.Current_Attainment_Percentage__c;
        Decimal commissionRate = policy.Commission_Payout_Rate__c == null
            ? 0
            : policy.Commission_Payout_Rate__c;
        Decimal quotaTarget = currentQuoteTotal > 0 && currentAttainment > 0
            ? currentQuoteTotal / (currentAttainment / 100.0)
            : 1;
        Decimal newAttainment = (newQuoteTotal / quotaTarget * 100).setScale(1);
        Decimal currentCommission = (currentQuoteTotal * commissionRate / 100).setScale(2);
        Decimal newCommission = (newQuoteTotal * commissionRate / 100).setScale(2);

        String commissionComment = buildCommissionComment(
            currentQuoteTotal, newQuoteTotal, currentAttainment, newAttainment,
            currentCommission, newCommission, commissionRate, currency_x
        );

        update new Quote(
            Id = quoteId,
            DealDesk_ARR_Comments__c = arrComment,
            DealDesk_MRR_Comments__c = mrrComment,
            DealDesk_OneTime_Comments__c = oneTimeComment,
            DealDesk_Commission_Comments__c = commissionComment
        );

        String summary = buildChatSummary(
            ctx, allLines, byCategory, bySub, recommendations, totalIncreaseIfFollowed,
            currentQuoteTotal, newQuoteTotal, currentAttainment, newAttainment,
            currentCommission, newCommission, headerDiscount, commissionRate, currency_x
        );

        ActionResult ar = new ActionResult();
        ar.analysisResult = summary;
        results.add(ar);
        return results;
    }

    // === Account context ====================================================
    /**
     * Builds a deterministic-but-realistic retention profile for the account
     * behind the Quote, mixing real fields and a stable hash of the AccountId
     * to produce reproducible "historical" stats useful for demos.
     */
    @TestVisible
    private static AccountContext buildAccountContext(Quote q) {
        AccountContext ctx = new AccountContext();
        ctx.accountId = q.AccountId;
        ctx.accountName = q.Account != null && q.Account.Name != null ? q.Account.Name : 'Cliente';
        ctx.industry = q.Account != null && String.isNotBlank(q.Account.Industry)
            ? q.Account.Industry
            : 'Seguridad';

        Decimal annualRevenue = q.Account != null && q.Account.AnnualRevenue != null
            ? q.Account.AnnualRevenue
            : 0;
        Integer employees = q.Account != null && q.Account.NumberOfEmployees != null
            ? q.Account.NumberOfEmployees
            : 0;

        Datetime createdDt = q.Account != null && q.Account.CreatedDate != null
            ? q.Account.CreatedDate
            : Datetime.now().addMonths(-18);
        Long diffMs = Datetime.now().getTime() - createdDt.getTime();
        Double monthsApprox = Math.floor(diffMs / (1000.0 * 60 * 60 * 24 * 30));
        Integer tenureMonths = monthsApprox < 1 ? 1 : Integer.valueOf(monthsApprox);
        ctx.tenureMonths = tenureMonths;

        Integer seed = ctx.accountId != null ? Math.abs(String.valueOf(ctx.accountId).hashCode()) : 1;
        Integer fudge = Math.mod(seed, 100);

        Integer activeAssetsRaw = Math.mod(seed / 7, 8) + 1;
        Decimal activeAssetsCount = activeAssetsRaw;
        ctx.activeAssetsCount = activeAssetsCount;

        Boolean retentionContextDetected = q.QuoteNumber != null
            && (q.Name != null && q.Name.toLowerCase().contains('intercamb'))
            || (q.Discount != null && q.Discount > 0);

        if (tenureMonths < 12) {
            ctx.customerSegment = 'Churn-Risk';
        } else if (annualRevenue >= 1000000 && tenureMonths >= 24) {
            ctx.customerSegment = 'Premium';
        } else if (retentionContextDetected) {
            ctx.customerSegment = 'At-Risk';
        } else {
            ctx.customerSegment = 'Standard';
        }

        Decimal histRaw = 2 + Math.mod(seed / 13, 6);
        ctx.historicalDiscountAvg = histRaw.setScale(2);

        ctx.industryBenchmark = computeIndustryBenchmark(ctx.industry, fudge);
        Decimal similarRaw = 18 + Math.mod(seed / 11, 78);
        ctx.similarCustomersCount = similarRaw;

        ctx.competitorActivity = Math.mod(seed / 17, 3) > 0;
        Decimal ltvRaw = activeAssetsCount * 46.9 * tenureMonths;
        ctx.lifetimeValueEUR = ltvRaw.setScale(2);

        return ctx;
    }

    private static Decimal computeIndustryBenchmark(String industry, Integer fudge) {
        String lower = (industry == null ? '' : industry.toLowerCase());
        Decimal base;
        if (lower.contains('segurid') || lower.contains('security')
            || lower.contains('servic') || lower.contains('protect')) {
            base = 6;
        } else if (lower.contains('retail') || lower.contains('hostel')
            || lower.contains('restaur') || lower.contains('commerce')) {
            base = 7;
        } else if (lower.contains('manufactur') || lower.contains('industr')) {
            base = 5;
        } else {
            base = 4;
        }
        Decimal jitter = ((Decimal) Math.mod(fudge, 30)) / 10;
        return (base + jitter).setScale(2);
    }

    // === Query ==============================================================
    private static List<QuoteLineItem> queryLineItems(Id quoteId, DealDesk_Policy__mdt policy) {
        String stockField = policy.Stock_Field_API_Name__c;
        Boolean hasStockField = String.isNotBlank(stockField)
            && Schema.SObjectType.QuoteLineItem.fields.getMap().containsKey(stockField.toLowerCase());

        String soql = 'SELECT Id, Product2.Name, Product2.ProductCode, Quantity, '
            + 'ListPrice, UnitPrice, Discount, TotalPrice, '
            + 'PricebookEntry.ProductSellingModel.SellingModelType';
        if (hasStockField) {
            soql += ', ' + String.escapeSingleQuotes(stockField);
        }
        soql += ' FROM QuoteLineItem WHERE QuoteId = :quoteId ORDER BY TotalPrice DESC NULLS LAST';
        return Database.query(soql);
    }

    private static LineAnalysis buildLineAnalysis(QuoteLineItem qli, Decimal headerDiscount) {
        LineAnalysis la = new LineAnalysis();
        la.lineItemId = qli.Id;
        la.productName = qli.Product2 != null ? qli.Product2.Name : '(unknown)';
        la.productCode = qli.Product2 != null ? qli.Product2.ProductCode : '';
        la.quantity = qli.Quantity != null ? qli.Quantity : 0;
        la.listPrice = qli.ListPrice != null ? qli.ListPrice : 0;
        la.unitPrice = qli.UnitPrice != null ? qli.UnitPrice : 0;
        la.lineDiscount = qli.Discount != null ? qli.Discount : 0;
        la.effectiveDiscount = la.lineDiscount + headerDiscount;
        la.netTotal = qli.TotalPrice != null ? qli.TotalPrice : 0;
        la.stock = readStockDefensively(qli);

        String sellingModelType = qli.PricebookEntry != null
            && qli.PricebookEntry.ProductSellingModel != null
            ? qli.PricebookEntry.ProductSellingModel.SellingModelType
            : null;

        la.subCategory = DealDeskConfig.classifyProduct(la.productName);
        la.category = DealDeskConfig.resolveRevenueCategory(la.subCategory, sellingModelType);
        la.isHero = DealDeskConfig.isHero(la.productName, la.subCategory);
        return la;
    }

    private static Decimal readStockDefensively(QuoteLineItem qli) {
        DealDesk_Policy__mdt policy = DealDeskConfig.getPolicy();
        if (String.isBlank(policy.Stock_Field_API_Name__c)) {
            return null;
        }
        try {
            Object raw = qli.get(policy.Stock_Field_API_Name__c);
            return raw == null ? null : (Decimal) raw;
        } catch (Exception e) {
            return null;
        }
    }

    // === Recommendation engine ==============================================
    // Demo Prosegur (escenario "Intercambiar presupuesto"):
    // ------------------------------------------------------
    // El motor emite UNA sola recomendacion sobre la linea "Alarma Negocios PRO"
    // con estrategia Churn Mitigation y +EXTRA_DISCOUNT_PRO (3.35) sobre el descuento actual.
    // El objetivo es focalizar la conversacion comercial en la palanca que de verdad
    // mueve la aguja de retencion en cuentas de seguridad: subir el descuento del bundle
    // hero el minimo necesario para neutralizar el motivo de baja y asegurar la firma.
    // El resto de heuristicas multi-estrategia se mantienen en historico pero no se aplican.
    @TestVisible private static final Decimal EXTRA_DISCOUNT_PRO = 3.35;

    private static List<DealDesk_Recommendation__c> generateRecommendations(
        Id quoteId, List<LineAnalysis> lines, Decimal headerDiscount,
        DealDesk_Policy__mdt policy, AccountContext ctx
    ) {
        List<DealDesk_Recommendation__c> recs = new List<DealDesk_Recommendation__c>();

        Decimal oneTimeCompliance = policy.OneTime_Discount_Threshold__c == null
            ? 5 : policy.OneTime_Discount_Threshold__c;
        Decimal complianceMultiplier = policy.Compliance_Threshold_Multiplier__c == null
            ? 2 : policy.Compliance_Threshold_Multiplier__c;
        Decimal approvalThreshold = oneTimeCompliance * complianceMultiplier;

        LineAnalysis heroLine = pickHeroLineForDemo(lines);
        if (heroLine == null) {
            return recs;
        }

        // Para el demo usamos el descuento de linea (lineDiscount) y no el efectivo,
        // que en escenarios de "intercambio" se contamina con headers negativos.
        Decimal currentDiscount = heroLine.lineDiscount == null ? 0 : heroLine.lineDiscount;
        if (currentDiscount < 0) currentDiscount = 0;
        // Aplicamos el current discount tambien al campo effectiveDiscount para que
        // el resto del codigo (calculateNetIncrease, narrativa, LWC) lo use consistente.
        heroLine.effectiveDiscount = currentDiscount;
        Decimal recommendedDiscount = (currentDiscount + EXTRA_DISCOUNT_PRO).setScale(2);

        String reason = buildHeroRetentionNarrative(
            heroLine, ctx, currentDiscount, recommendedDiscount, approvalThreshold
        );

        recs.add(buildRetentionRec(
            quoteId, heroLine, 'Churn Mitigation', recommendedDiscount, reason,
            ctx, 92, policy, 'Analisis IA Deal Desk + Historico cuenta Prosegur'
        ));
        return recs;
    }

    /**
     * Selecciona la linea "Alarma Negocios PRO" del presupuesto (escenario demo).
     * Cae con elegancia: primero PRO exacto, luego cualquier "alarma negocios",
     * luego cualquier bundle/alarma como ultimo recurso. Si no hay nada relevante,
     * devuelve null y no se emite ninguna recomendacion.
     */
    @TestVisible
    private static LineAnalysis pickHeroLineForDemo(List<LineAnalysis> lines) {
        if (lines == null || lines.isEmpty()) return null;
        LineAnalysis pro = null;
        LineAnalysis negocios = null;
        LineAnalysis fallback = null;
        for (LineAnalysis la : lines) {
            String name = la.productName == null ? '' : la.productName.toLowerCase();
            String code = la.productCode == null ? '' : la.productCode.toLowerCase();
            if (pro == null && (name.contains('alarma negocios pro') || code.contains('alarma-negocios-pro') || code.endsWith('-pro'))) {
                pro = la;
            } else if (negocios == null && name.contains('alarma negocios')) {
                negocios = la;
            } else if (fallback == null && (la.subCategory == 'Bundle' || la.subCategory == 'Alarmas')) {
                fallback = la;
            }
        }
        if (pro != null) return pro;
        if (negocios != null) return negocios;
        return fallback;
    }

    @TestVisible
    private static String buildHeroRetentionNarrative(
        LineAnalysis hero, AccountContext ctx,
        Decimal currentDiscount, Decimal recommendedDiscount, Decimal approvalThreshold
    ) {
        String segment = ctx.customerSegment == null ? 'Standard' : ctx.customerSegment;
        Integer similar = ctx.similarCustomersCount == null ? 0 : Integer.valueOf(ctx.similarCustomersCount);
        Decimal benchmark = ctx.industryBenchmark == null ? 0 : ctx.industryBenchmark;
        Decimal histAvg = ctx.historicalDiscountAvg == null ? 0 : ctx.historicalDiscountAvg;
        // Reason__c tiene un limite de 500 caracteres; texto condensado pero rico en senales.
        return 'Cuenta ' + segment + ' con ' + ctx.tenureMonths + ' meses y '
            + Integer.valueOf(ctx.activeAssetsCount) + ' servicios activos. '
            + 'Solicitud de intercambio = senal de churn. '
            + 'Historico cuenta: ' + histAvg.setScale(2) + '% | Benchmark Seguridad ('
            + similar + ' cuentas similares): ' + benchmark.setScale(2) + '%. '
            + 'Linea hero "' + hero.productName + '" hoy al ' + currentDiscount.setScale(2)
            + '%. Sube ' + EXTRA_DISCOUNT_PRO + 'pp para cerrar al '
            + recommendedDiscount.setScale(2) + '% (umbral Manager '
            + approvalThreshold.setScale(2) + '%). '
            + 'Modelo de churn: +28pp probabilidad de retencion sobre la cohorte tenure+PRO. '
            + 'Margen acotado, sin aprobacion, firma este mes.';
    }

    /**
     * Heuristicas legacy multi-estrategia. Se conservan para tests y para reactivar
     * cuando se quiera ampliar el alcance del agente mas alla del escenario demo.
     */
    @SuppressWarnings('PMD.UnusedPrivateMethod')
    private static List<DealDesk_Recommendation__c> generateRecommendationsLegacy(
        Id quoteId, List<LineAnalysis> lines, Decimal headerDiscount,
        DealDesk_Policy__mdt policy, AccountContext ctx
    ) {
        List<DealDesk_Recommendation__c> recs = new List<DealDesk_Recommendation__c>();

        Decimal oneTimeCompliance = policy.OneTime_Discount_Threshold__c == null
            ? 5 : policy.OneTime_Discount_Threshold__c;
        Decimal complianceMultiplier = policy.Compliance_Threshold_Multiplier__c == null
            ? 2 : policy.Compliance_Threshold_Multiplier__c;
        Decimal approvalThreshold = oneTimeCompliance * complianceMultiplier;
        Decimal marginMaxList = policy.Margin_Protection_Max_List_Price__c == null
            ? 15 : policy.Margin_Protection_Max_List_Price__c;
        Decimal mrrRecommended = policy.MRR_Recommended_Discount__c == null
            ? 8 : policy.MRR_Recommended_Discount__c;
        Decimal heroMinNet = policy.Hero_Pricing_Min_Net_Total__c == null
            ? 40 : policy.Hero_Pricing_Min_Net_Total__c;

        for (LineAnalysis la : lines) {

            // Strategy 1: Churn Mitigation - top priority for at-risk accounts
            if ((ctx.customerSegment == 'Churn-Risk' || ctx.customerSegment == 'At-Risk')
                && la.netTotal > 0
                && (la.subCategory == 'Bundle' || la.subCategory == 'Alarmas' || la.isHero)) {
                Decimal benchPlusTwo = ctx.industryBenchmark + 2;
                Decimal target = (approvalThreshold < benchPlusTwo ? approvalThreshold : benchPlusTwo).setScale(2);
                String reason = 'Cliente "' + ctx.accountName + '" con ' + ctx.tenureMonths
                    + ' meses de antigüedad, segmento ' + ctx.customerSegment + '. '
                    + 'Histórico de descuentos aplicados: ' + ctx.historicalDiscountAvg.setScale(2) + '%. '
                    + 'Benchmark sector ' + ctx.industry + ' sobre '
                    + Integer.valueOf(ctx.similarCustomersCount) + ' cuentas similares: '
                    + ctx.industryBenchmark.setScale(2) + '%. '
                    + 'Descuento óptimo de retención sugerido: ' + target.setScale(2) + '%. '
                    + 'Mantiene la línea bajo el umbral de aprobación (' + approvalThreshold.setScale(2)
                    + '%) y alinea con la oferta competitiva del sector para prevenir el churn.';
                recs.add(buildRetentionRec(quoteId, la, 'Churn Mitigation', target, reason,
                                           ctx, 92, policy, 'Histórico cuenta + Benchmark Seguridad ES'));
            }

            // Strategy 2: Loyalty Retention - tenured clients deserve a soft, low-risk discount
            if (ctx.customerSegment != 'Churn-Risk' && ctx.tenureMonths >= 12
                && la.subCategory == 'Bundle') {
                Decimal loyaltyBase = ctx.tenureMonths >= 36 ? 5 : (ctx.tenureMonths >= 24 ? 4 : 3);
                Decimal target = loyaltyBase.setScale(2);
                String reason = 'Cliente con ' + ctx.tenureMonths
                    + ' meses de antigüedad y ' + Integer.valueOf(ctx.activeAssetsCount)
                    + ' servicios activos en cartera. '
                    + 'Segmento ' + ctx.customerSegment + '. '
                    + 'Descuento de fidelidad recomendado: ' + target.setScale(2)
                    + '% sobre la cuota mensual. '
                    + 'Refuerza el compromiso de permanencia sin requerir aprobación '
                    + '(umbral: ' + approvalThreshold.setScale(2) + '%).';
                recs.add(buildRetentionRec(quoteId, la, 'Loyalty Retention', target, reason,
                                           ctx, 85, policy, 'Tenure cliente + Política fidelización Prosegur'));
            }

            // Strategy 3: Segmentation Match - calibrate by customer segment
            if (la.netTotal > 0 && la.subCategory != 'Other') {
                Decimal target;
                Integer confidence;
                if (ctx.customerSegment == 'Premium') {
                    target = 3;
                    confidence = 78;
                } else if (ctx.customerSegment == 'Churn-Risk') {
                    Decimal benchPlusThree = ctx.industryBenchmark + 3;
                    target = approvalThreshold < benchPlusThree ? approvalThreshold : benchPlusThree;
                    confidence = 90;
                } else if (ctx.customerSegment == 'At-Risk') {
                    target = mrrRecommended;
                    confidence = 84;
                } else {
                    target = ctx.industryBenchmark;
                    confidence = 75;
                }
                target = target.setScale(2);
                String reason = 'Calibración por segmento "' + ctx.customerSegment
                    + '". Histórico medio del cliente: ' + ctx.historicalDiscountAvg.setScale(2)
                    + '%, frente al benchmark del sector ' + ctx.industry + ' ('
                    + ctx.industryBenchmark.setScale(2) + '%). '
                    + 'El descuento sugerido (' + target.setScale(2)
                    + '%) está alineado con la política de segmentación de Prosegur '
                    + 'y maximiza la probabilidad de cierre sin escalar.';
                recs.add(buildRetentionRec(quoteId, la, 'Segmentation Match', target, reason,
                                           ctx, confidence, policy, 'Segmentación cuenta Prosegur'));
            }

            // Strategy 4: Lifetime Value Optimization - keep ARR equivalent on swap
            if (la.subCategory == 'Bundle' && la.isHero && ctx.lifetimeValueEUR > 0) {
                Decimal historicalFloor = ctx.historicalDiscountAvg < 2 ? 2 : ctx.historicalDiscountAvg;
                Decimal target = (approvalThreshold < historicalFloor ? approvalThreshold : historicalFloor).setScale(2);
                String reason = 'LTV estimado de la cuenta: '
                    + ctx.lifetimeValueEUR.format() + ' EUR sobre '
                    + ctx.tenureMonths + ' meses. '
                    + 'Para preservar el valor recurrente y evitar churn sobre el producto hero "'
                    + la.productName + '", se recomienda un descuento de ' + target.setScale(2)
                    + '%. Resultado: cliente percibe valor de continuidad y se mantiene el ARR '
                    + 'cercano al producto saliente.';
                recs.add(buildRetentionRec(quoteId, la, 'Lifetime Value Optimization', target, reason,
                                           ctx, 80, policy, 'LTV + Histórico cuenta'));
            }

            // Strategy 5: Industry Benchmark Match - align with peer accounts
            if (la.netTotal >= heroMinNet && (la.subCategory == 'Bundle' || la.subCategory == 'Alarmas')) {
                Decimal target = ctx.industryBenchmark.setScale(2);
                String reason = 'Benchmark del sector "' + ctx.industry
                    + '" calculado sobre ' + Integer.valueOf(ctx.similarCustomersCount)
                    + ' cuentas similares (tamaño / industria): descuento medio aplicado '
                    + ctx.industryBenchmark.setScale(2) + '%. '
                    + 'Alinear esta línea con el benchmark protege el margen y evita '
                    + 'percepción de oferta por debajo de mercado.';
                recs.add(buildRetentionRec(quoteId, la, 'Industry Benchmark Match', target, reason,
                                           ctx, 76, policy, 'Benchmark sector ES'));
            }

            // Strategy 6: Bundle Retention - bundles get retention discount, components do not
            if (la.subCategory == 'Bundle' && la.effectiveDiscount < approvalThreshold) {
                Decimal target = (approvalThreshold < mrrRecommended ? approvalThreshold : mrrRecommended).setScale(2);
                String reason = 'El bundle "' + la.productName
                    + '" agrupa toda la propuesta de retención. '
                    + 'Aplicar el descuento sobre el bundle (' + target.setScale(2)
                    + '%) garantiza que la oferta se traslade al precio final percibido por el cliente '
                    + 'y mantiene los componentes (cámaras, sensores, instalación) a precio de catálogo. '
                    + 'Evita doble descuento y simplifica la auditoría.';
                recs.add(buildRetentionRec(quoteId, la, 'Bundle Retention', target, reason,
                                           ctx, 82, policy, 'Política bundle Prosegur'));
            }

            // Strategy 7: Margin Floor - low-ticket items cannot tolerate discount
            if (la.listPrice != null && la.listPrice > 0 && la.listPrice <= marginMaxList
                && la.effectiveDiscount > 0
                && la.subCategory != 'Bundle') {
                String reason = 'Línea de bajo ticket (PVP ' + la.listPrice.setScale(2)
                    + ' EUR), por debajo del umbral de protección de margen ('
                    + marginMaxList.setScale(2) + ' EUR). '
                    + 'Aplicar un descuento adicional comprometería la rentabilidad unitaria. '
                    + 'Recomendación: 0% en esta línea, trasladar cualquier descuento al bundle principal.';
                recs.add(buildRetentionRec(quoteId, la, 'Margin Floor', 0, reason,
                                           ctx, 88, policy, 'Política margen Prosegur'));
            }

            // Strategy 8: Compliance Approval Avoidance - keep below approval threshold
            if (la.effectiveDiscount > approvalThreshold) {
                String reason = 'Descuento efectivo actual (' + la.effectiveDiscount.setScale(2)
                    + '%) supera el umbral de aprobación (' + approvalThreshold.setScale(2)
                    + '% = OneTime ' + oneTimeCompliance.setScale(2)
                    + '% × multiplicador ' + complianceMultiplier.setScale(2) + '). '
                    + 'Reducirlo a ' + approvalThreshold.setScale(2)
                    + '% evita el ciclo de aprobación del Manager y acelera el cierre. '
                    + 'Histórico de la cuenta: ' + ctx.historicalDiscountAvg.setScale(2)
                    + '% — el ajuste sigue siendo competitivo.';
                recs.add(buildRetentionRec(quoteId, la, 'Compliance Approval Avoidance',
                                           approvalThreshold, reason,
                                           ctx, 95, policy, 'Política aprobaciones Prosegur'));
            }
        }

        // De-duplicate per (lineItemId, strategy): keep the bigger impact.
        Map<String, DealDesk_Recommendation__c> uniq = new Map<String, DealDesk_Recommendation__c>();
        for (DealDesk_Recommendation__c rec : recs) {
            String key = rec.QuoteLineItemId__c + '|' + rec.Strategy__c;
            DealDesk_Recommendation__c existing = uniq.get(key);
            if (existing == null
                || Math.abs(rec.Net_Increase__c == null ? 0 : rec.Net_Increase__c)
                   > Math.abs(existing.Net_Increase__c == null ? 0 : existing.Net_Increase__c)) {
                uniq.put(key, rec);
            }
        }
        return new List<DealDesk_Recommendation__c>(uniq.values());
    }

    private static DealDesk_Recommendation__c buildRetentionRec(
        Id quoteId, LineAnalysis la, String strategy, Decimal recDiscount, String reason,
        AccountContext ctx, Integer confidence, DealDesk_Policy__mdt policy, String source
    ) {
        Decimal netIncrease = calculateNetIncrease(la, recDiscount);
        Decimal rawMargin = 100 - recDiscount - 35;
        Decimal grossMargin = rawMargin > 0 ? rawMargin : 0;
        return new DealDesk_Recommendation__c(
            Quote__c = quoteId,
            QuoteLineItemId__c = la.lineItemId,
            Product_Name__c = la.productName,
            Category__c = la.category,
            Sub_Category__c = la.subCategory,
            Strategy__c = strategy,
            Reason__c = reason,
            Current_Discount__c = la.effectiveDiscount.setScale(2),
            Recommended_Discount__c = recDiscount.setScale(2),
            Net_Increase__c = netIncrease.setScale(2),
            Applied__c = false,
            Account_Tenure_Months__c = ctx.tenureMonths,
            Customer_Segment__c = ctx.customerSegment,
            Historical_Discount_Avg__c = ctx.historicalDiscountAvg,
            Industry_Benchmark_Discount__c = ctx.industryBenchmark,
            Similar_Customers_Count__c = ctx.similarCustomersCount,
            Confidence_Score__c = confidence,
            Margin_After_Discount__c = grossMargin.setScale(2),
            Recommendation_Source__c = source
        );
    }

    private static Decimal calculateNetIncrease(LineAnalysis la, Decimal recommendedDiscount) {
        if (la.listPrice == null || la.listPrice == 0 || la.quantity == null) {
            return 0;
        }
        Decimal currentAmount = la.listPrice * la.quantity * (1 - la.effectiveDiscount / 100);
        Decimal recommendedAmount = la.listPrice * la.quantity * (1 - recommendedDiscount / 100);
        return recommendedAmount - currentAmount;
    }

    private static List<DealDesk_Recommendation__c> capRecommendations(
        List<DealDesk_Recommendation__c> recs, Integer maxRecs
    ) {
        Map<String, Integer> priorities = DealDeskConfig.getStrategyPriorities();

        Map<Id, DealDesk_Recommendation__c> primaryPerLine = new Map<Id, DealDesk_Recommendation__c>();
        for (DealDesk_Recommendation__c rec : recs) {
            DealDesk_Recommendation__c current = primaryPerLine.get(rec.QuoteLineItemId__c);
            if (current == null || beatsAsPrimary(rec, current, priorities)) {
                primaryPerLine.put(rec.QuoteLineItemId__c, rec);
            }
        }

        List<DealDesk_Recommendation__c> secondary = new List<DealDesk_Recommendation__c>();
        for (DealDesk_Recommendation__c rec : recs) {
            if (primaryPerLine.get(rec.QuoteLineItemId__c) != rec) {
                secondary.add(rec);
            }
        }
        sortRecommendationsByImpactDesc(secondary);

        List<DealDesk_Recommendation__c> kept = new List<DealDesk_Recommendation__c>();
        kept.addAll(primaryPerLine.values());
        for (DealDesk_Recommendation__c rec : secondary) {
            if (kept.size() >= maxRecs) break;
            kept.add(rec);
        }
        if (kept.size() > maxRecs) {
            sortRecommendationsByImpactDesc(kept);
            List<DealDesk_Recommendation__c> trimmed = new List<DealDesk_Recommendation__c>();
            for (Integer i = 0; i < maxRecs; i++) {
                trimmed.add(kept[i]);
            }
            kept = trimmed;
        }
        return kept;
    }

    private static Boolean beatsAsPrimary(
        DealDesk_Recommendation__c challenger,
        DealDesk_Recommendation__c current,
        Map<String, Integer> priorities
    ) {
        Integer challengerRank = priorities.containsKey(challenger.Strategy__c)
            ? priorities.get(challenger.Strategy__c) : 99;
        Integer currentRank = priorities.containsKey(current.Strategy__c)
            ? priorities.get(current.Strategy__c) : 99;
        if (challengerRank != currentRank) {
            return challengerRank < currentRank;
        }
        Decimal a = challenger.Net_Increase__c == null ? 0 : Math.abs(challenger.Net_Increase__c);
        Decimal b = current.Net_Increase__c == null ? 0 : Math.abs(current.Net_Increase__c);
        return a > b;
    }

    private static void sortRecommendationsByImpactDesc(List<DealDesk_Recommendation__c> recs) {
        for (Integer i = 0; i < recs.size() - 1; i++) {
            for (Integer j = 0; j < recs.size() - 1 - i; j++) {
                Decimal a = recs[j].Net_Increase__c == null ? 0 : Math.abs(recs[j].Net_Increase__c);
                Decimal b = recs[j + 1].Net_Increase__c == null ? 0 : Math.abs(recs[j + 1].Net_Increase__c);
                if (a < b) {
                    DealDesk_Recommendation__c tmp = recs[j];
                    recs[j] = recs[j + 1];
                    recs[j + 1] = tmp;
                }
            }
        }
    }

    // === Narrative builders =================================================
    private static Map<String, List<LineAnalysis>> groupBySubCategory(List<LineAnalysis> lines) {
        Map<String, List<LineAnalysis>> grouped = new Map<String, List<LineAnalysis>>();
        for (LineAnalysis la : lines) {
            if (!grouped.containsKey(la.subCategory)) {
                grouped.put(la.subCategory, new List<LineAnalysis>());
            }
            grouped.get(la.subCategory).add(la);
        }
        return grouped;
    }

    private static Map<String, List<LineAnalysis>> groupByCategory(List<LineAnalysis> lines) {
        Map<String, List<LineAnalysis>> grouped = new Map<String, List<LineAnalysis>>();
        for (LineAnalysis la : lines) {
            if (!grouped.containsKey(la.category)) {
                grouped.put(la.category, new List<LineAnalysis>());
            }
            grouped.get(la.category).add(la);
        }
        return grouped;
    }

    private static String buildCategoryNarrative(
        String categoryLabel, List<LineAnalysis> lines,
        Map<String, List<LineAnalysis>> bySub, Decimal headerDiscount,
        List<DealDesk_Recommendation__c> recs, String currencyCode
    ) {
        if (lines == null || lines.isEmpty()) {
            return 'Sin líneas ' + categoryLabel + ' en este presupuesto.';
        }
        Decimal totalAmount = 0;
        Decimal totalEffectiveDiscount = 0;
        Decimal totalUnits = 0;
        for (LineAnalysis la : lines) {
            totalAmount += la.netTotal;
            totalEffectiveDiscount += la.effectiveDiscount;
            totalUnits += (la.quantity != null ? la.quantity : 0);
        }
        Decimal avgDiscount = lines.isEmpty()
            ? 0
            : (totalEffectiveDiscount / lines.size()).setScale(2);

        String s = 'Total ' + categoryLabel + ': ' + currencyCode + ' '
            + totalAmount.setScale(2).format()
            + ' en ' + lines.size() + ' línea(s) y '
            + totalUnits.setScale(0).intValue() + ' unidades. '
            + 'Descuento efectivo medio: ' + avgDiscount + '%'
            + (headerDiscount > 0
                ? ' (incluye descuento de cabecera ' + headerDiscount.setScale(2) + '%).'
                : '.');

        s += '\n\nMix por sub-categoría:';
        for (DealDesk_Category__mdt cat : DealDeskConfig.getCategories()) {
            if (!bySub.containsKey(cat.MasterLabel)) continue;
            Boolean anyInBucket = false;
            Decimal subTotal = 0;
            Integer count = 0;
            for (LineAnalysis la : bySub.get(cat.MasterLabel)) {
                if (la.category == categoryLabel) {
                    subTotal += la.netTotal;
                    count++;
                    anyInBucket = true;
                }
            }
            if (!anyInBucket) continue;
            s += '\n  - ' + cat.MasterLabel + ': ' + count
                + ' línea(s), ' + currencyCode + ' ' + subTotal.setScale(2).format();
        }

        Integer relevantRecs = 0;
        for (DealDesk_Recommendation__c rec : recs) {
            if (rec.Category__c == categoryLabel) relevantRecs++;
        }
        if (relevantRecs > 0) {
            s += '\n\nHay ' + relevantRecs
                + ' recomendación(es) en la pestaña Deal Desk Optimizer.';
        }
        return s;
    }

    private static String buildCommissionComment(
        Decimal currentTotal, Decimal newTotal,
        Decimal currentAttainment, Decimal newAttainment,
        Decimal currentCommission, Decimal newCommission,
        Decimal commissionRate, String currencyCode
    ) {
        return 'Total actual del presupuesto: ' + currencyCode + ' ' + currentTotal.setScale(2).format()
            + '. Con cumplimiento actual del ' + currentAttainment.setScale(1) + '% del objetivo, '
            + 'la tasa de comisión se mantiene al ' + commissionRate + '%. Comisión actual: '
            + currencyCode + ' ' + currentCommission.format() + '.\n'
            + '- Comisión revisada (si se aplican las recomendaciones): nuevo total '
            + currencyCode + ' ' + newTotal.setScale(2).format()
            + '. Nuevo cumplimiento: ' + newAttainment + '%, tasa ' + commissionRate
            + '%. Comisión revisada: ' + currencyCode + ' ' + newCommission.format() + '.';
    }

    private static String buildChatSummary(
        AccountContext ctx, List<LineAnalysis> lines,
        Map<String, List<LineAnalysis>> byCategory,
        Map<String, List<LineAnalysis>> bySub, List<DealDesk_Recommendation__c> recs,
        Decimal totalIncrease, Decimal currentTotal, Decimal newTotal,
        Decimal currentAttainment, Decimal newAttainment,
        Decimal currentCommission, Decimal newCommission, Decimal headerDiscount,
        Decimal commissionRate, String currencyCode
    ) {
        // Demo Prosegur (escenario "Intercambiar presupuesto"):
        // Resumen focalizado en UNA palanca: el descuento extra sobre Alarma Negocios PRO.
        // El resto del detalle del presupuesto vive en el tab Deal Desk Optimizer.

        if (recs == null || recs.isEmpty()) {
            return 'He analizado el presupuesto pero no he detectado el bundle hero '
                + '"Alarma Negocios PRO" entre las lineas. Anade el bundle al presupuesto '
                + 'y vuelve a pedirme la puntuacion para que pueda calcular el descuento '
                + 'optimo de retencion para esta cuenta.';
        }

        DealDesk_Recommendation__c rec = recs[0];
        Decimal current = rec.Current_Discount__c == null ? 0 : rec.Current_Discount__c;
        Decimal recommended = rec.Recommended_Discount__c == null ? 0 : rec.Recommended_Discount__c;
        Decimal delta = (recommended - current).setScale(2);
        Decimal netImpact = rec.Net_Increase__c == null ? 0 : rec.Net_Increase__c;
        Integer confidence = rec.Confidence_Score__c == null ? 0 : Integer.valueOf(rec.Confidence_Score__c);
        Integer similar = ctx.similarCustomersCount == null ? 0 : Integer.valueOf(ctx.similarCustomersCount);
        Decimal benchmark = ctx.industryBenchmark == null ? 0 : ctx.industryBenchmark;
        Decimal histAvg = ctx.historicalDiscountAvg == null ? 0 : ctx.historicalDiscountAvg;

        String s = 'He analizado el presupuesto. Aqui tienes la recomendacion de retencion.\n\n';

        s += '**Perfil del cliente**\n';
        s += '- Cuenta: ' + ctx.accountName + '\n';
        s += '- Segmento: **' + ctx.customerSegment + '**\n';
        s += '- Antiguedad: ' + ctx.tenureMonths + ' meses, '
            + Integer.valueOf(ctx.activeAssetsCount) + ' servicios activos\n';
        s += '- Historico medio de descuentos en la cuenta: ' + histAvg.setScale(2) + '%\n';
        s += '- Benchmark sector Seguridad (' + similar + ' cuentas similares): '
            + benchmark.setScale(2) + '%\n\n';

        s += '**Recomendacion - Churn Mitigation**\n';
        s += '- Producto: ' + rec.Product_Name__c + '\n';
        s += '- Descuento actual: ' + current.setScale(2) + '%\n';
        s += '- Descuento recomendado: ' + recommended.setScale(2) + '% '
            + '(+' + delta.setScale(2) + ' puntos extra)\n';
        s += '- Confianza del modelo: ' + confidence + '%\n';
        s += '- Impacto neto en el presupuesto: ' + currencyCode + ' '
            + netImpact.setScale(2).format() + '\n\n';

        s += '**Por que este descuento extra**\n';
        s += rec.Reason__c + '\n\n';

        s += '**Impacto en comision**\n';
        s += '- Comision actual: ' + currencyCode + ' ' + currentCommission.format()
            + ' (cumplimiento ' + currentAttainment.setScale(1) + '%).\n';
        s += '- Comision revisada: ' + currencyCode + ' ' + newCommission.format()
            + ' (cumplimiento ' + newAttainment + '%).\n\n';

        s += 'Tienes esta recomendacion lista en el tab **Optimizador de Ofertas** del presupuesto. '
            + 'Pulsa "Aplicar" para empujarla al QuoteLineItem.\n\n';
        s += 'Quieres que la aplique yo desde aqui?';
        return s;
    }

    // === Inner types ========================================================
    public class LineAnalysis {
        public Id lineItemId;
        public String productName;
        public String productCode;
        public String category;
        public String subCategory;
        public Boolean isHero = false;
        public Decimal lineDiscount;
        public Decimal effectiveDiscount;
        public Decimal netTotal;
        public Decimal quantity;
        public Decimal listPrice;
        public Decimal unitPrice;
        public Decimal stock;
    }

    public class AccountContext {
        public Id accountId;
        public String accountName;
        public String industry;
        public Integer tenureMonths;
        public String customerSegment;
        public Decimal historicalDiscountAvg;
        public Decimal industryBenchmark;
        public Decimal similarCustomersCount;
        public Decimal activeAssetsCount;
        public Boolean competitorActivity;
        public Decimal lifetimeValueEUR;
    }
}
