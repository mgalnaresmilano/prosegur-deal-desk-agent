// =====================================================================
// Upsert Deal Desk Custom Metadata records (Prosegur edition)
// ---------------------------------------------------------------------
// Ejecuta:  sf apex run --target-org <ALIAS> --file scripts/apex/upsertCmtRecords.apex
//
// Por qué este script: el deploy SOAP estándar de force-app/main/default/customMetadata/*.md-meta.xml
// devuelve UNKNOWN_EXCEPTION en orgs con Spring '26 / API 66.0. Esta vía con
// Metadata.Operations.enqueueDeployment es la oficial y no falla.
// =====================================================================

Metadata.DeployContainer mdContainer = new Metadata.DeployContainer();

// ------------- DealDesk_Policy.Default -------------
Metadata.CustomMetadata policy = new Metadata.CustomMetadata();
policy.fullName = 'DealDesk_Policy.Default';
policy.label = 'Default';

Map<String, Object> policyValues = new Map<String, Object>{
    'ARR_Discount_Threshold__c' => 15.0,
    'ARR_Recommended_Discount__c' => 8.0,
    'Commission_Payout_Rate__c' => 6.5,
    'Compliance_Threshold_Multiplier__c' => 2.0,
    'Currency_Code__c' => 'EUR',
    'Current_Attainment_Percentage__c' => 62.0,
    'Hero_Pricing_Min_Net_Total__c' => 40.0,
    'MRR_Discount_Threshold__c' => 15.0,
    'MRR_Recommended_Discount__c' => 8.0,
    'Margin_Protection_Max_List_Price__c' => 15.0,
    'Max_Recommendations__c' => 6.0,
    'OneTime_Discount_Threshold__c' => 5.0,
    'OneTime_Recommended_Discount__c' => 2.0,
    'Stock_Alignment_Ratio__c' => 0.8,
    'Volume_Bonus_Discount__c' => 3.0,
    'Volume_Bonus_Threshold__c' => 5.0
};
for (String k : policyValues.keySet()) {
    Metadata.CustomMetadataValue cmv = new Metadata.CustomMetadataValue();
    cmv.field = k;
    cmv.value = policyValues.get(k);
    policy.values.add(cmv);
}
mdContainer.addMetadata(policy);

// ------------- DealDesk_Category (9 Prosegur) -------------
Map<String, Map<String, Object>> categories = new Map<String, Map<String, Object>>{
    'Bundle' => new Map<String, Object>{
        'Display_Order__c' => 1.0,
        'Hero_Keywords__c' => 'alarma negocios,bundle negocios',
        'Is_Hero_Category__c' => true,
        'Keywords__c' => 'bundle,pack,negocios,negocio',
        'Selling_Model_Category__c' => 'MRR'
    },
    'Alarmas' => new Map<String, Object>{
        'Display_Order__c' => 2.0,
        'Hero_Keywords__c' => 'alarma negocios,alarma sin luz,alarma pro',
        'Is_Hero_Category__c' => true,
        'Keywords__c' => 'alarma,alarmas',
        'Selling_Model_Category__c' => 'MRR'
    },
    'Camaras' => new Map<String, Object>{
        'Display_Order__c' => 3.0,
        'Hero_Keywords__c' => 'camara ip,camara exterior',
        'Is_Hero_Category__c' => false,
        'Keywords__c' => 'camara,camaras,videovigilancia,cctv',
        'Selling_Model_Category__c' => 'MRR'
    },
    'Sensores' => new Map<String, Object>{
        'Display_Order__c' => 4.0,
        'Hero_Keywords__c' => '',
        'Is_Hero_Category__c' => false,
        'Keywords__c' => 'sensor,sensores,detector,detectores,humo,co,inundacion',
        'Selling_Model_Category__c' => 'OneTime'
    },
    'Servicios' => new Map<String, Object>{
        'Display_Order__c' => 5.0,
        'Hero_Keywords__c' => 'cra,acuda,verificacion',
        'Is_Hero_Category__c' => false,
        'Keywords__c' => 'servicio,servicios,cra,acuda,verificacion,monitorizacion',
        'Selling_Model_Category__c' => 'MRR'
    },
    'Instalacion' => new Map<String, Object>{
        'Display_Order__c' => 6.0,
        'Hero_Keywords__c' => '',
        'Is_Hero_Category__c' => false,
        'Keywords__c' => 'instalacion,montaje,puesta en marcha,configuracion',
        'Selling_Model_Category__c' => 'OneTime'
    },
    'Accesorios' => new Map<String, Object>{
        'Display_Order__c' => 7.0,
        'Hero_Keywords__c' => '',
        'Is_Hero_Category__c' => false,
        'Keywords__c' => 'accesorio,accesorios,mando,llavero,placa,pegatina',
        'Selling_Model_Category__c' => 'OneTime'
    },
    'Comunicacion' => new Map<String, Object>{
        'Display_Order__c' => 8.0,
        'Hero_Keywords__c' => '',
        'Is_Hero_Category__c' => false,
        'Keywords__c' => 'gsm,gprs,4g,5g,ip,wifi,modulo comunicacion',
        'Selling_Model_Category__c' => 'OneTime'
    },
    'Other' => new Map<String, Object>{
        'Display_Order__c' => 99.0,
        'Hero_Keywords__c' => '',
        'Is_Hero_Category__c' => false,
        'Keywords__c' => '',
        'Selling_Model_Category__c' => 'OneTime'
    }
};

for (String catName : categories.keySet()) {
    Metadata.CustomMetadata cat = new Metadata.CustomMetadata();
    cat.fullName = 'DealDesk_Category.' + catName;
    cat.label = catName;
    Map<String, Object> vals = categories.get(catName);
    for (String k : vals.keySet()) {
        Metadata.CustomMetadataValue cmv = new Metadata.CustomMetadataValue();
        cmv.field = k;
        cmv.value = vals.get(k);
        cat.values.add(cmv);
    }
    mdContainer.addMetadata(cat);
}

// ------------- DealDesk_Strategy_Priority (8 estrategias) -------------
Map<String, Decimal> strategies = new Map<String, Decimal>{
    'Churn_Mitigation' => 1.0,
    'Loyalty_Retention' => 2.0,
    'Bundle_Retention' => 3.0,
    'Compliance_Approval_Avoidance' => 4.0,
    'Margin_Floor' => 5.0,
    'Industry_Benchmark_Match' => 6.0,
    'Segmentation_Match' => 7.0,
    'Lifetime_Value_Optimization' => 8.0
};
Map<String, String> labels = new Map<String, String>{
    'Churn_Mitigation' => 'Churn Mitigation',
    'Loyalty_Retention' => 'Loyalty Retention',
    'Bundle_Retention' => 'Bundle Retention',
    'Compliance_Approval_Avoidance' => 'Compliance Approval Avoidance',
    'Margin_Floor' => 'Margin Floor',
    'Industry_Benchmark_Match' => 'Industry Benchmark Match',
    'Segmentation_Match' => 'Segmentation Match',
    'Lifetime_Value_Optimization' => 'Lifetime Value Optimization'
};

for (String stratName : strategies.keySet()) {
    Metadata.CustomMetadata strat = new Metadata.CustomMetadata();
    strat.fullName = 'DealDesk_Strategy_Priority.' + stratName;
    strat.label = labels.get(stratName);

    Metadata.CustomMetadataValue active = new Metadata.CustomMetadataValue();
    active.field = 'Active__c';
    active.value = true;
    strat.values.add(active);

    Metadata.CustomMetadataValue priority = new Metadata.CustomMetadataValue();
    priority.field = 'Priority__c';
    priority.value = strategies.get(stratName);
    strat.values.add(priority);

    mdContainer.addMetadata(strat);
}

Id deployId = Metadata.Operations.enqueueDeployment(mdContainer, null);
System.debug('CMT deploy enqueued: ' + deployId);
System.debug('Verifica el resultado con: sf project deploy report --job-id ' + deployId + ' --target-org <ALIAS>');
