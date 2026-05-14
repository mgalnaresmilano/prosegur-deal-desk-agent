# Deal Desk Agent for Revenue Cloud — Prosegur Edition

Proyecto Salesforce DX listo para desplegar que entrega un **agente Agentforce
Deal Desk** para Revenue Cloud customizado al escenario de retención de
**Prosegur**: cuando un cliente intenta cambiar / desactivar su alarma, el
agente analiza el presupuesto, deriva el segmento del cliente a partir del
histórico y el benchmark del sector, y propone el descuento óptimo justificado
con datos. Las recomendaciones aparecen tanto en el chat como en un tab
dedicado **Deal Desk Optimizer** en el presupuesto, con un botón "Aplicar"
por línea.

> Despliega `force-app/` en cualquier org Revenue Cloud + Agentforce con
> `sf project deploy start` y el agente queda listo. Los umbrales,
> categorías, prioridades de estrategia y código de divisa se ajustan vía
> Custom Metadata Types — sin tocar Apex.

## Qué entrega el paquete

| Artefacto | Propósito |
|---|---|
| `DealDeskAnalyzer.cls` | `@InvocableMethod` **Score Quote for Deal Desk** + lógica de retención con `AccountContext` |
| `DealDeskApplyRecommendations.cls` | `@InvocableMethod` **Apply Deal Desk Recommendations** + `applyOne` para el LWC |
| `DealDeskRecommendationsController.cls` | `@AuraEnabled` para el LWC `dealDeskOptimizer` |
| `DealDeskConfig.cls` | Fachada cacheada sobre los 3 CMT |
| `DealDesk_Recommendation__c` | Hijo Master-Detail de `Quote` (20 campos, 8 de enriquecimiento Prosegur) |
| `DealDesk_*_Comments__c` en `Quote` | 4 LongTextArea con el resumen del análisis |
| `DealDesk_Policy__mdt` | Umbrales, comisión, divisa, max recomendaciones (calibrado Prosegur) |
| `DealDesk_Category__mdt` | 9 categorías Prosegur (Alarmas, Cámaras, Sensores, Servicios, Accesorios, Instalación, Bundle, Comunicación, Other) |
| `DealDesk_Strategy_Priority__mdt` | Orden de prioridad de las 8 estrategias de retención |
| `Deal_Desk_Agent.genAiPlugin` | Topic Agentforce (instrucciones en español) |
| 2 `genAiFunction` | Bind de las acciones Apex al plugin |
| LWC `dealDeskOptimizer` | Tab "Deal Desk Optimizer" en el presupuesto |
| Flexipage `Quote_Deal_Desk_Optimizer` | Página record de Quote con el tab dedicado |
| 2 Permission Sets | `Deal_Desk_Agent` (CRUD completo + class access), `DealDesk_Recommendations_Access` (solo FLS) |

## Las 8 estrategias de retención Prosegur

El motor ejecuta todas las estrategias por línea de presupuesto y elige la mejor
por línea según la prioridad configurada en
`DealDesk_Strategy_Priority__mdt`:

| # | Estrategia | Disparador |
|---|---|---|
| 1 | **Churn Mitigation** | Cliente en segmento `Churn-Risk` o `At-Risk` + bundle/alarma/hero |
| 2 | **Loyalty Retention** | Tenure ≥ 12 meses, sin alertas de churn — descuento de fidelidad sobre el bundle |
| 3 | **Segmentation Match** | Descuento calibrado por segmento (Premium, Standard, At-Risk, Churn-Risk) |
| 4 | **Lifetime Value Optimization** | Productos hero — preservar el ARR equivalente del producto saliente |
| 5 | **Industry Benchmark Match** | Líneas Bundle/Alarmas alineadas con el descuento medio del sector |
| 6 | **Bundle Retention** | Bundles reciben el descuento; componentes se mantienen a catálogo |
| 7 | **Margin Floor** | Líneas de bajo ticket no toleran descuento adicional |
| 8 | **Compliance Approval Avoidance** | Mantiene el descuento bajo el umbral de aprobación (10%) |

## Perfil de cliente sintético

Para cada presupuesto el analyzer construye un `AccountContext` mezclando:

- Campos reales del `Account`: `Industry`, `NumberOfEmployees`, `CreatedDate`,
  `AnnualRevenue`.
- Histórico determinista hashed sobre `AccountId` (reproducible y demo-friendly):
  `tenureMonths`, `customerSegment`, `historicalDiscountAvg`,
  `industryBenchmark`, `similarCustomersCount`, `lifetimeValueEUR`.

Estos datos se persisten en los 8 campos de enriquecimiento del
`DealDesk_Recommendation__c` (`Account_Tenure_Months__c`,
`Customer_Segment__c`, `Historical_Discount_Avg__c`,
`Industry_Benchmark_Discount__c`, `Similar_Customers_Count__c`,
`Confidence_Score__c`, `Margin_After_Discount__c`,
`Recommendation_Source__c`) para que el tab y el chat puedan justificar cada
recomendación con cifras. El campo `Recommendation_Source__c` marca el origen
de la cifra ("Histórico cuenta + Benchmark Seguridad ES", "Política aprobaciones
Prosegur"...) — fácil de cablear contra Data Cloud / CDC real en una iteración
futura.

## Prerrequisitos

- Org Salesforce con licencias **Revenue Cloud** provisionadas
  (Quote / QuoteLineItem con `PricebookEntry.ProductSellingModel`).
- **Agentforce / Einstein GPT** activo (`Setup → Einstein → Generative AI` y
  `Setup → Agents`).
- Salesforce CLI (`sf`) v2.x.
- API **66.0** (Spring '26) o superior.

## Instalación

```bash
git clone https://github.com/mgalnaresmilano/deal-desk-agent-for-revenue-cloud.git
cd deal-desk-agent-for-revenue-cloud
# Fase 1 — schema, lógica y permisos
sf project deploy start --target-org <YOUR_ALIAS> \
  --source-dir force-app/main/default/objects \
  --source-dir force-app/main/default/classes \
  --source-dir force-app/main/default/permissionsets

# Fase 2 — UI (LWC + Flexipage) y Agentforce (functions + plugin)
sf project deploy start --target-org <YOUR_ALIAS> \
  --source-dir force-app/main/default/lwc \
  --source-dir force-app/main/default/flexipages \
  --source-dir force-app/main/default/genAiFunctions \
  --source-dir force-app/main/default/genAiPlugins

# Fase 3 — registros de Custom Metadata (Apex anónimo para evitar
# UNKNOWN_EXCEPTION del SOAP deploy con CMT records)
sf apex run --target-org <YOUR_ALIAS> --file scripts/apex/upsertCmtRecords.apex

# Permission sets
sf org assign permset --name Deal_Desk_Agent --target-org <YOUR_ALIAS>
sf org assign permset --name DealDesk_Recommendations_Access --target-org <YOUR_ALIAS>
```

> **Por qué Apex anónimo para los CMT records**: el deploy SOAP estándar
> con `customMetadata/*.md-meta.xml` devuelve `UNKNOWN_EXCEPTION` en orgs
> con Spring '26 / API 66.0. Usamos `Metadata.Operations.enqueueDeployment`
> que es el camino oficial y bypassa ese bug del SOAP layer.

> **Schema del topic (GenAiPlugin)**: el `Deal_Desk_Agent.genAiPlugin-meta.xml`
> usa el formato de API ≥ 62.0 con `pluginType`, `language`, `scope`,
> `developerName` y `genAiPluginInstructions[]` — el viejo formato con
> `topicDescription` / `topicInstructions` / `topicScope` ya no es válido
> en Winter '26+.

A continuación añade el topic `Deal_Desk_Agent.genAiPlugin` a tu agente
Agentforce existente — ver [docs/agent-setup.md](docs/agent-setup.md).

## Activar el tab Deal Desk Optimizer en el presupuesto

El despliegue trae la Flexipage `Quote_Deal_Desk_Optimizer` pero **no la
activa automáticamente** como página por defecto del objeto Quote. Pasos
manuales (~30 segundos):

1. `Setup → Object Manager → Quote → Lightning Record Pages`.
2. Selecciona **Quote - Deal Desk Optimizer** y haz click en **Activation**.
3. Pestaña **Org Default** → **Assign as Org Default** → selecciona Desktop /
   Phone y guarda.

A partir de ese momento, cualquier presupuesto muestra:
- Tab **Detalles** con campos del Quote y los 4 comentarios Deal Desk.
- Tab **Deal Desk Optimizer** con el LWC `dealDeskOptimizer`: cards por
  recomendación, badges de estrategia, descuento actual → recomendado,
  impacto neto en EUR, barra de confianza, microcopy con segmento/tenure/
  benchmark/muestra, y botones **Aplicar** + **Aplicar todas**.
- Lateral con la related list **DealDesk Recommendations**.

> Si prefieres no cambiar la página por defecto del org, abre Lightning App
> Builder en tu Flexipage actual y añade el componente
> `c:dealDeskOptimizer` en un nuevo tab.

## Probarlo

1. Crea un presupuesto de ejemplo:

   ```bash
   sf apex run -f scripts/apex/createSampleQuote.apex --target-org <YOUR_ALIAS>
   ```

   Anota el Quote Id que imprime el script.

2. Abre Agentforce y pide:

   > Puntúa el presupuesto `<QUOTE_ID>` para Deal Desk.

   El agente responde con el **perfil del cliente** (segmento, antigüedad,
   benchmark sector, LTV), un **resumen por categoría** y las
   **recomendaciones agrupadas por estrategia** con impacto neto y comisión
   revisada. Cierra invitándote al tab Deal Desk Optimizer.

3. Abre el presupuesto en el navegador y entra al tab **Deal Desk Optimizer**.
   Verás cada recomendación con su justificación. Haz click en **Aplicar** en
   cualquier card o en **Aplicar todas** para empujar los descuentos a los
   QuoteLineItems en bloque.

4. Si prefieres ejecutar el apply desde el chat, dile al agente:

   > Aplica las recomendaciones a ese presupuesto.

   Confirmará el número de líneas actualizadas.

## Customización

Todo lo que solía estar hardcoded vive ahora en CMT bajo
[force-app/main/default/customMetadata/](force-app/main/default/customMetadata/).
Ver [docs/customization.md](docs/customization.md) para recetas sobre:

- Ajuste de umbrales de política, comisión o divisa.
- Añadir una nueva sub-categoría de producto (otro tipo de servicio Prosegur).
- Reordenar / desactivar estrategias.
- Apuntar la lectura de campos custom de `QuoteLineItem` (p.ej. stock).
- Cambiar la lógica del benchmark del sector (`computeIndustryBenchmark` en
  `DealDeskAnalyzer.cls`).

## Arquitectura

Ver [docs/architecture.md](docs/architecture.md) para el flujo de runtime,
el modelo de datos y el diagrama de secuencia Score → Recommend → Apply.

## Licencia

[MIT](LICENSE).
