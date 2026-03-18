/* ==========================================================================================
   PROYECTO: Data Warehouse Analítico del Mercado Eléctrico Español (ENTSO-E)
   ARCHIVO: 06_quality_checks.sql
   DESCRIPCIÓN: Checklist de calidad de datos y modelo dimensional.
========================================================================================== */

USE dwh_mercado_electrico_es;

/* ---------------------------------------------------------------------------------------
   1. CONTROL DE NULOS EN CLAVES PRIMARIAS Y FORÁNEAS
   Objetivo: Asegurar que no hay registros "ciegos" en el Core. Un valor nulo en 
   id_date, id_area o id_production_type rompería cualquier JOIN en la capa semántica.
--------------------------------------------------------------------------------------- */
SELECT 
    'fct_generation' AS tabla,
    SUM(CASE WHEN id_date IS NULL THEN 1 ELSE 0 END) AS null_date,
    SUM(CASE WHEN id_area IS NULL THEN 1 ELSE 0 END) AS null_area,
    SUM(CASE WHEN id_production_type IS NULL THEN 1 ELSE 0 END) AS null_tech,
    SUM(CASE WHEN generation_mw IS NULL THEN 1 ELSE 0 END) AS null_metric
FROM fct_generation
UNION ALL
SELECT 
    'fct_energy_prices' AS tabla,
    SUM(CASE WHEN id_date IS NULL THEN 1 ELSE 0 END) AS null_date,
    SUM(CASE WHEN id_area IS NULL THEN 1 ELSE 0 END) AS null_area,
    0, -- No aplica tech
    SUM(CASE WHEN day_ahead_price_eur IS NULL THEN 1 ELSE 0 END) AS null_metric
FROM fct_energy_prices;


/* ---------------------------------------------------------------------------------------
   2. CONTROL DE DUPLICADOS DE NEGOCIO
   Objetivo: Validar que el grano de la tabla de hechos se respeta.
   Lógica: En fct_generation, no puede haber dos registros para la misma hora, 
   misma área y misma tecnología simultáneamente.
--------------------------------------------------------------------------------------- */
SELECT 
    start_time, 
    id_area, 
    id_production_type, 
    COUNT(*) AS registros_duplicados
FROM fct_generation
GROUP BY start_time, id_area, id_production_type
HAVING COUNT(*) > 1;


/* ---------------------------------------------------------------------------------------
   3. CONTROL DE ORFANDAD DE CLAVES
   Objetivo: Buscar filas en las Tablas de Hechos que no tengan su correspondiente 
   fila en las Dimensiones. Si el resultado es > 0, el ETL (Paso 03) ha fallado.
--------------------------------------------------------------------------------------- */

-- Orfandad de Áreas en Precios
SELECT COUNT(f.id_area) AS areas_huerfanas
FROM fct_energy_prices f
LEFT JOIN dim_area a ON f.id_area = a.id_area
WHERE a.id_area IS NULL;

-- Orfandad de Tipos de Producción en Generación
SELECT COUNT(f.id_production_type) AS tipos_huerfanos
FROM fct_generation f
LEFT JOIN dim_production_type p ON f.id_production_type = p.id_production_type
WHERE p.id_production_type IS NULL;


/* ---------------------------------------------------------------------------------------
   4. VALIDACIÓN DE RANGOS DE NEGOCIO Y VALORES RAROS
   Objetivo: Detectar "outliers" o fallos de los sensores de origen basándonos en la 
   lógica del mercado eléctrico europeo.
--------------------------------------------------------------------------------------- */

-- Precios: En el mercado europeo, el suelo técnico suele ser -500 € y el techo 3000-4000 €.
SELECT 
    'Precios Fuera de Rango' AS alerta,
    start_time,
    day_ahead_price_eur
FROM fct_energy_prices
WHERE day_ahead_price_eur < -500 OR day_ahead_price_eur > 4000;

-- Generación: No debería haber valores negativos en la generación pura (salvo 
-- el bombeo, pero suele tratarse aparte) y no debería haber picos absurdamente altos.
SELECT 
    'Generación Anómala' AS alerta,
    id_production_type,
    generation_mw
FROM fct_generation
WHERE generation_mw < 0 OR generation_mw > 50000;


/* ---------------------------------------------------------------------------------------
   5. CONSISTENCIA TEMPORAL EXTRA
   Objetivo: Verificar que no hayamos cargado datos de años que no corresponden 
   al alcance temporal definido para el proyecto.
--------------------------------------------------------------------------------------- */
SELECT 
    MIN(d.full_date) AS fecha_inicio,
    MAX(d.full_date) AS fecha_fin
FROM fct_total_load f
JOIN dim_date d ON f.id_date = d.id_date;