/**
 * Applies the recommended discount adjustments produced by DealDeskAnalyzer
 * to the matching QuoteLineItems. Strategy priority comes from the
 * DealDesk_Strategy_Priority__mdt records (configurable per org via CMT).
 *
 * Exposed via @InvocableMethod so it can be used by the
 * `Apply Deal Desk Recommendations` GenAi function, and as static helpers for
 * the Deal Desk Optimizer LWC (per-recommendation apply + apply-all).
 */
public with sharing class DealDeskApplyRecommendations {

    public class ActionRequest {
        @InvocableVariable(required=true description='The Salesforce Record ID of the Quote whose recommendations should be applied')
        public Id quoteId;
    }

    public class ActionResult {
        @InvocableVariable(description='Confirmation message with the count of quote lines updated')
        public String confirmationMessage;
    }

    @InvocableMethod(
        label='Apply Deal Desk Recommendations'
        description='Aplica los descuentos recomendados (DealDesk Recommendation) a las líneas de presupuesto asociadas, respetando la prioridad de estrategia configurada en DealDesk_Strategy_Priority__mdt. Marca cada recomendación procesada como Aplicada (Status = Applied). Devuelve un mensaje de confirmación en español con el número de líneas actualizadas. Úsalo cuando el usuario confirme que quiere aplicar las recomendaciones.'
    )
    public static List<ActionResult> applyRecommendations(List<ActionRequest> requests) {
        List<ActionResult> results = new List<ActionResult>();
        if (requests == null || requests.isEmpty() || requests[0].quoteId == null) {
            ActionResult r = new ActionResult();
            r.confirmationMessage = 'Error: no se ha recibido ningún Quote ID.';
            results.add(r);
            return results;
        }

        Id quoteId = requests[0].quoteId;
        ApplyResult applyResult = applyAllInternal(quoteId);

        ActionResult ar = new ActionResult();
        ar.confirmationMessage = 'He aplicado las recomendaciones a tu presupuesto.\n'
            + 'Líneas actualizadas: ' + applyResult.appliedCount + ' de '
            + applyResult.totalCount + '. '
            + 'Las recomendaciones aparecen ahora como Aplicadas en el tab '
            + '**Deal Desk Optimizer** del presupuesto.';
        results.add(ar);

        return results;
    }

    /**
     * Applies a single recommendation to its QuoteLineItem.
     * Returns true if the discount was successfully written.
     */
    public static Boolean applyOne(Id recommendationId) {
        if (recommendationId == null) {
            return false;
        }
        List<DealDesk_Recommendation__c> recs = [
            SELECT Id, QuoteLineItemId__c, Recommended_Discount__c, Applied__c
            FROM DealDesk_Recommendation__c
            WHERE Id = :recommendationId
            LIMIT 1
        ];
        if (recs.isEmpty()) {
            return false;
        }
        DealDesk_Recommendation__c rec = recs[0];
        if (rec.QuoteLineItemId__c == null) {
            return false;
        }
        Decimal pct = rec.Recommended_Discount__c == null ? 0 : rec.Recommended_Discount__c;
        update new QuoteLineItem(Id = rec.QuoteLineItemId__c, Discount = pct);
        rec.Applied__c = true;
        update rec;
        return true;
    }

    /**
     * Applies every pending recommendation for the given Quote. Returns an
     * ApplyResult with the counts used by both the invocable wrapper and the
     * Optimizer LWC.
     */
    public static ApplyResult applyAllInternal(Id quoteId) {
        ApplyResult out = new ApplyResult();
        if (quoteId == null) {
            return out;
        }

        List<DealDesk_Recommendation__c> recs = [
            SELECT Id, QuoteLineItemId__c, Product_Name__c, Category__c,
                   Strategy__c, Sub_Category__c, Reason__c,
                   Current_Discount__c, Recommended_Discount__c,
                   Net_Increase__c, Applied__c
            FROM DealDesk_Recommendation__c
            WHERE Quote__c = :quoteId
              AND Applied__c = false
            ORDER BY Net_Increase__c DESC NULLS LAST
        ];

        out.totalCount = recs.size();
        if (recs.isEmpty()) {
            return out;
        }

        Map<String, Integer> strategyPriority = DealDeskConfig.getStrategyPriorities();

        Set<Id> lineItemIds = new Set<Id>();
        Map<Id, DealDesk_Recommendation__c> bestRecPerLine = new Map<Id, DealDesk_Recommendation__c>();
        for (DealDesk_Recommendation__c rec : recs) {
            lineItemIds.add(rec.QuoteLineItemId__c);
            DealDesk_Recommendation__c current = bestRecPerLine.get(rec.QuoteLineItemId__c);
            Integer recRank = strategyPriority.containsKey(rec.Strategy__c)
                ? strategyPriority.get(rec.Strategy__c) : 99;
            Integer currentRank = (current == null
                || !strategyPriority.containsKey(current.Strategy__c))
                ? 99
                : strategyPriority.get(current.Strategy__c);
            if (current == null || recRank < currentRank) {
                bestRecPerLine.put(rec.QuoteLineItemId__c, rec);
            }
        }

        Map<Id, QuoteLineItem> lineItemMap = new Map<Id, QuoteLineItem>(
            [SELECT Id, Discount, UnitPrice, ListPrice
             FROM QuoteLineItem
             WHERE Id IN :lineItemIds]
        );

        // Revenue Cloud accepts Discount (Percentage) ONLY when no other
        // pricing field is touched in the same DML. Setting Discount +
        // UnitPrice together triggers FIELD_INTEGRITY_EXCEPTION. We only
        // touch Discount; the Pricing Engine recomputes the rest on view.
        List<QuoteLineItem> toUpdate = new List<QuoteLineItem>();
        for (Id qliId : bestRecPerLine.keySet()) {
            QuoteLineItem qli = lineItemMap.get(qliId);
            if (qli == null) continue;
            Decimal pct = bestRecPerLine.get(qliId).Recommended_Discount__c;
            if (pct == null) pct = 0;
            toUpdate.add(new QuoteLineItem(Id = qliId, Discount = pct));
        }

        for (DealDesk_Recommendation__c rec : recs) {
            if (lineItemMap.containsKey(rec.QuoteLineItemId__c)) {
                rec.Applied__c = true;
                out.appliedCount++;
            }
        }

        if (!toUpdate.isEmpty()) {
            update toUpdate;
        }
        if (!recs.isEmpty()) {
            update recs;
        }
        return out;
    }

    public class ApplyResult {
        public Integer appliedCount = 0;
        public Integer totalCount = 0;
    }
}
