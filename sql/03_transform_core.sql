/* ==========================================================================================
   PROYECTO: Data Warehouse Analítico del Mercado Eléctrico Español (ENTSO-E)
   ARCHIVO: 03_transform_core.sql
   DESCRIPCIÓN: Transformación y carga de datos desde la capa Staging (RAW) a la capa Core.
==========================================================================================*/

USE dwh_mercado_electrico_es;

/* ---------------------------------------------------------------------------------------
   PREPARACIÓN: Idempotencia del Script
   Desactivamos el chequeo de claves foráneas temporalmente. Esto permite vaciar las 
   dimensiones y volver a cargar todo el modelo desde cero sin errores de bloqueo. 
   Garantiza que el script sea 100% reproducible.
--------------------------------------------------------------------------------------- */
SET FOREIGN_KEY_CHECKS = 0;
TRUNCATE TABLE fct_generation;
TRUNCATE TABLE fct_total_load;
TRUNCATE TABLE fct_energy_prices;
TRUNCATE TABLE dim_production_type;
TRUNCATE TABLE dim_area;
TRUNCATE TABLE dim_date;
SET FOREIGN_KEY_CHECKS = 1;

/* ---------------------------------------------------------------------------------------
   FASE 1: CARGA DE DIMENSIONES
   Deben cargarse primero para satisfacer las Foreign Keys de las tablas de hechos.
--------------------------------------------------------------------------------------- */

-- dim_area: Normalización de nombres geográficos y limpieza de texto.
-- Unificamos el código técnico de zona de puja ('BZN|ES') con el nombre descriptivo ('Spain (ES)') 
-- para asegurar la consistencia y evitar duplicidades en los JOINs posteriores.
INSERT INTO dim_area (area_name, country_code)
SELECT DISTINCT 
    CASE 
        WHEN area = 'BZN|ES' THEN 'Spain (ES)'
        ELSE area 
    END AS area_standard, 'ES'
FROM (
    SELECT area FROM stg_energy_prices_raw
    UNION
    SELECT area FROM stg_total_load_raw
    UNION
    SELECT area FROM stg_generation_per_type_raw
) AS areas_unificadas;

SELECT * FROM dim_area;

-- dim_date: Generación dinámica del calendario mediante CTE Recursiva.
-- El límite superior se calcula dinámicamente basándose en la última fecha de ingesta.
-- Esto hace que el pipeline sea escalable y no dependa de fechas "hardcodeadas".
INSERT INTO dim_date (id_date, full_date, date_year, date_month, date_day, date_day_of_week, is_weekend)
WITH RECURSIVE dates AS (
    SELECT CAST('2026-01-01' AS DATE) AS curr_date
    UNION ALL
    SELECT DATE_ADD(curr_date, INTERVAL 1 DAY)
    FROM dates
    WHERE curr_date < (
        SELECT DATE(MAX(ingested_at)) FROM stg_energy_prices_raw
    )
)
SELECT 
    CAST(DATE_FORMAT(curr_date, '%Y%m%d') AS UNSIGNED) AS id_date,
    curr_date AS full_date,
    YEAR(curr_date) AS date_year,
    MONTH(curr_date) AS date_month,
    DAY(curr_date) AS date_day,
    WEEKDAY(curr_date) + 1 AS date_day_of_week,
    CASE WHEN WEEKDAY(curr_date) IN (5, 6) THEN 1 ELSE 0 END AS is_weekend
FROM dates;

SELECT * FROM dim_date;


-- dim_production_type: Catálogo maestro de tecnologías de generación.
-- Extraemos los valores únicos directamente de la fuente cruda.
INSERT INTO dim_production_type (production_name)
SELECT 
	DISTINCT production_type
FROM
	stg_generation_per_type_raw;

SELECT * FROM dim_production_type dpt;


/* ---------------------------------------------------------------------------------------
   FASE 2: CARGA DE TABLAS DE HECHOS
--------------------------------------------------------------------------------------- */

-- fct_energy_prices: Precios del mercado diario.
-- Limpieza de fechas: Usamos REPLACE para estandarizar separadores ('/' por '.') antes de convertir a DATETIME.
-- Casteo: Usamos NULLIF para transformar los guiones ('-') en verdaderos NULLs de SQL antes de castear a DECIMAL.
-- Filtrado: Solo incluimos registros con métricas válidas y descartamos datos futuros.
INSERT INTO fct_energy_prices (id_date, start_time, id_area, day_ahead_price_eur)
SELECT 
    CAST(DATE_FORMAT(STR_TO_DATE(REPLACE(LEFT(s.mtu_time, 16), '/', '.'), '%d.%m.%Y %H:%i'), '%Y%m%d') AS UNSIGNED) AS id_date,
    STR_TO_DATE(REPLACE(LEFT(s.mtu_time, 16), '/', '.'), '%d.%m.%Y %H:%i') AS start_time,
    a.id_area,
    CAST(NULLIF(s.day_ahead_price, '-') AS DECIMAL(10,2)) AS day_ahead_price_eur
FROM stg_energy_prices_raw s
JOIN dim_area a ON a.area_name = (
    CASE 
        WHEN s.area = 'BZN|ES' THEN 'Spain (ES)' 
        ELSE s.area 
    END
)
WHERE 
    STR_TO_DATE(REPLACE(LEFT(s.mtu_time, 16), '/', '.'), '%d.%m.%Y %H:%i') <= s.ingested_at
    AND s.day_ahead_price IS NOT NULL 
    AND s.day_ahead_price <> '';

SELECT * FROM fct_energy_prices;


-- fct_total_load: Curva de demanda (Real y Forecast).
-- Filtrado lógico: Un registro se considera válido y se carga si al menos una de las dos 
-- métricas (actual o forecast) contiene datos válidos, evitando perder franjas horarias.
INSERT INTO fct_total_load (id_date, start_time, id_area, actual_load_mw, forecast_load_mw)
SELECT
	 CAST(DATE_FORMAT(STR_TO_DATE(REPLACE(LEFT(stlr.mtu_time, 16), '/', '.'), '%d.%m.%Y %H:%i'), '%Y%m%d') AS UNSIGNED) AS id_date,
	 STR_TO_DATE(REPLACE(LEFT(stlr.mtu_time, 16), '/', '.'), '%d.%m.%Y %H:%i') AS start_time,
	 da.id_area,
	 CAST(NULLIF(stlr.actual_load, '-') AS DECIMAL(12,2)) AS actual_load_mw,
     CAST(NULLIF(stlr.forecast_load, '-') AS DECIMAL(12,2)) AS forecast_load_mw
FROM stg_total_load_raw stlr
JOIN dim_area da ON da.area_name = (
    CASE 
        WHEN stlr.area = 'BZN|ES' THEN 'Spain (ES)' 
        ELSE stlr.area 
    END)
WHERE
    STR_TO_DATE(REPLACE(LEFT(stlr.mtu_time, 16), '/', '.'), '%d.%m.%Y %H:%i') <= stlr.ingested_at
    AND ((stlr.actual_load IS NOT NULL AND stlr.actual_load NOT IN ('', '-')) OR (stlr.forecast_load IS NOT NULL AND stlr.forecast_load NOT IN ('', '-')));

SELECT * FROM fct_total_load;


-- fct_generation: Desglose de generación por tecnología.
-- Limpieza de texto: Se aplica TRIM() en production_type para evitar errores de JOIN 
-- causados por espacios en blanco invisibles heredados del CSV.
-- Filtrado extremo: Se descartan explícitamente valores sucios como 'n/a', '-' o strings vacíos.
INSERT INTO fct_generation (id_date, start_time, id_area, id_production_type, generation_mw)
SELECT
	CAST(DATE_FORMAT(STR_TO_DATE(REPLACE(LEFT(sgptr.mtu_time, 16), '/', '.'), '%d.%m.%Y %H:%i'), '%Y%m%d') AS UNSIGNED) AS id_date,
	STR_TO_DATE(REPLACE(LEFT(sgptr.mtu_time, 16), '/', '.'), '%d.%m.%Y %H:%i') AS start_time,
	da.id_area,
	dpt.id_production_type,
	 CAST(NULLIF(sgptr.generation_mw, '-') AS DECIMAL(12,2)) AS generation_mw
FROM stg_generation_per_type_raw sgptr
JOIN dim_area da ON da.area_name = (
    CASE 
        WHEN sgptr.area = 'BZN|ES' THEN 'Spain (ES)' 
        ELSE sgptr.area 
    END)
JOIN dim_production_type dpt ON dpt.production_name = TRIM(sgptr.production_type)
WHERE 
	STR_TO_DATE(REPLACE(LEFT(sgptr.mtu_time, 16), '/', '.'), '%d.%m.%Y %H:%i') <= sgptr.ingested_at
	AND sgptr.generation_mw IS NOT NULL 
    AND TRIM(sgptr.generation_mw) NOT IN ('', '-', 'n/a');

SELECT * FROM fct_generation;