/* ==========================================================================================
   PROYECTO: Data Warehouse Analítico del Mercado Eléctrico Español (ENTSO-E)
   ARCHIVO: 04_semantic_views.sql
   DESCRIPCIÓN: Creación de la Capa Semántica.
==========================================================================================*/

USE dwh_mercado_electrico_es;

/* ---------------------------------------------------------------------------------------
   CAPA 3: SEMÁNTICA
--------------------------------------------------------------------------------------- */

/* ---------------------------------------------------------------------------------------
   VISTA ENRIQUECIDA 1: vw_generation_master
   Objetivo: Proporcionar una visión plana (desnormalizada) y legible de toda la generación.
   Lógica de negocio: Se añade un CASE WHEN para agrupar las tecnologías crudas en 
   macrocategorías entendibles por negocio ('Renovable', 'Baja en Carbono', 'Fósil').
--------------------------------------------------------------------------------------- */

CREATE OR REPLACE VIEW vw_generation_master AS
SELECT 
    d.full_date AS fecha,
    TIME(f.start_time) AS hora,
    d.date_year AS anio,
    d.date_month AS mes,
    d.date_day AS dia,
    d.date_day_of_week AS dia_semana,
    d.is_weekend AS es_fin_semana,
    a.area_name AS area,
    p.production_name AS tecnologia,
    CASE 
        WHEN p.production_name IN (
            'Biomass', 'Geothermal', 'Hydro Pumped Storage', 
            'Hydro Run-of-river and pondage', 'Hydro Water Reservoir', 
            'Marine', 'Other renewable', 'Solar', 'Wind Offshore', 'Wind Onshore'
        ) THEN 'Renovable'
        WHEN p.production_name = 'Nuclear' THEN 'Baja en Carbono'
        ELSE 'Fósil / No Renovable'
    END AS tipo_energia,
    f.generation_mw AS megavatios
FROM fct_generation f
JOIN dim_date d ON f.id_date = d.id_date
JOIN dim_area a ON f.id_area = a.id_area
JOIN dim_production_type p ON f.id_production_type = p.id_production_type;

SELECT * FROM vw_generation_master;



/* ---------------------------------------------------------------------------------------
   VISTA ANALÍTICA 1: vw_daily_market_metrics
   Objetivo: Resumir el comportamiento diario del mercado eléctrico para análisis financiero.
   Métricas calculadas: Precio medio, techo (MAX), suelo (MIN) y riesgo/volatilidad (STDDEV).
--------------------------------------------------------------------------------------- */

CREATE OR REPLACE VIEW vw_daily_market_metrics AS
SELECT 
    d.full_date AS fecha,
    a.area_name AS area,
    d.date_year AS anio,
    d.date_month AS mes,
    ROUND(AVG(f.day_ahead_price_eur), 2) AS precio_medio_eur,
    MAX(f.day_ahead_price_eur) AS precio_max_eur,
    MIN(f.day_ahead_price_eur) AS precio_min_eur,
    ROUND(STDDEV(f.day_ahead_price_eur), 2) AS volatilidad_eur,
    COUNT(f.start_time) AS horas_registradas
FROM fct_energy_prices f
JOIN dim_date d ON f.id_date = d.id_date
JOIN dim_area a ON f.id_area = a.id_area
GROUP BY d.full_date, a.area_name, d.date_year, d.date_month, d.is_weekend;

SELECT * FROM vw_daily_market_metrics;



/* ---------------------------------------------------------------------------------------
   VISTA ANALÍTICA 2: vw_renewable_energy_share
   Objetivo: Calcular el balance energético diario para auditorías de sostenibilidad.
   Métricas calculadas: Agregación de MW por origen y cálculo de la cuota de penetración 
   renovable porcentual (Share %), protegiendo contra divisiones por cero con NULLIF.
--------------------------------------------------------------------------------------- */

CREATE OR REPLACE VIEW vw_renewable_energy_share AS
SELECT 
    d.full_date AS fecha,
    a.area_name AS area,
    d.date_year AS anio,
    d.date_month AS mes,
    ROUND(SUM(CASE 
        WHEN p.production_name IN (
            'Biomass', 'Geothermal', 'Hydro Pumped Storage', 
            'Hydro Run-of-river and pondage', 'Hydro Water Reservoir', 
            'Marine', 'Other renewable', 'Solar', 'Wind Offshore', 'Wind Onshore'
        ) THEN f.generation_mw ELSE 0 
    END), 2) AS generacion_renovable_mw,
    ROUND(SUM(CASE 
        WHEN p.production_name = 'Nuclear' THEN f.generation_mw ELSE 0 
    END), 2) AS generacion_nuclear_mw,
    ROUND(SUM(CASE 
        WHEN p.production_name NOT IN (
            'Biomass', 'Geothermal', 'Hydro Pumped Storage', 
            'Hydro Run-of-river and pondage', 'Hydro Water Reservoir', 
            'Marine', 'Other renewable', 'Solar', 'Wind Offshore', 'Wind Onshore', 'Nuclear'
        ) THEN f.generation_mw ELSE 0 
    END), 2) AS generacion_fosil_mw,
    ROUND(SUM(f.generation_mw), 2) AS generacion_total_mw,
    ROUND(
        (SUM(CASE WHEN p.production_name IN ('Biomass', 'Geothermal', 'Hydro Pumped Storage', 'Hydro Run-of-river and pondage', 'Hydro Water Reservoir', 'Marine', 'Other renewable', 'Solar', 'Wind Offshore', 'Wind Onshore') THEN f.generation_mw ELSE 0 END) 
        / NULLIF(SUM(f.generation_mw), 0)) * 100, 
    2) AS cuota_renovable_pct
FROM fct_generation f
JOIN dim_date d ON f.id_date = d.id_date
JOIN dim_area a ON f.id_area = a.id_area
JOIN dim_production_type p ON f.id_production_type = p.id_production_type
GROUP BY d.full_date, a.area_name, d.date_year, d.date_month;

SELECT * FROM vw_renewable_energy_share;



/* ---------------------------------------------------------------------------------------
   VISTA ANALÍTICA 3: vw_load_forecast_deviation
   Objetivo: Medir la precisión y fiabilidad del pronóstico del operador del sistema.
   Métricas calculadas: Error absoluto (ABS), Error porcentual relativo al consumo real, 
   y Sesgo (Bias) para saber si el modelo tiende a sobrestimar o subestimar.
--------------------------------------------------------------------------------------- */

CREATE OR REPLACE VIEW vw_load_forecast_deviation AS
SELECT 
    d.full_date AS fecha,
    f.start_time AS hora,
    a.area_name AS area,
    d.date_year AS anio,
    d.is_weekend AS es_fin_semana,
    f.actual_load_mw AS demanda_real_mw,
    f.forecast_load_mw AS demanda_prevista_mw,
    ROUND(ABS(f.actual_load_mw - f.forecast_load_mw), 2) AS error_absoluto_mw,
    ROUND(
        (ABS(f.actual_load_mw - f.forecast_load_mw) / NULLIF(f.actual_load_mw, 0)) * 100, 
    2) AS error_porcentual_pct,
    ROUND(f.actual_load_mw - f.forecast_load_mw, 2) AS sesgo_mw
FROM fct_total_load f
JOIN dim_date d ON f.id_date = d.id_date
JOIN dim_area a ON f.id_area = a.id_area;

SELECT * FROM vw_load_forecast_deviation;