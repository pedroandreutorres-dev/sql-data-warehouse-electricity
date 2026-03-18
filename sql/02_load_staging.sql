/* =======================================================================================
   PROYECTO: Data Warehouse Analítico del Mercado Eléctrico Español (ENTSO-E)
   ARCHIVO: 02_load_staging.sql
   OBJETIVO: Perfilado de datos, validación de carga y detección de anomalías en RAW.
======================================================================================= */

USE dwh_mercado_electrico_es;

/* ---------------------------------------------------------------------------------------
   1. COMPROBACIÓN DE CONTEOS
   Objetivo: Verificar que el número de filas ingeridas coincide con los archivos origen 
   y asegurar que no ha habido pérdidas de datos durante la carga.
--------------------------------------------------------------------------------------- */

SELECT 'stg_energy_prices_raw' AS table_name, COUNT(*) AS n_rows FROM stg_energy_prices_raw
UNION ALL
SELECT 'stg_total_load_raw' AS table_name, COUNT(*) AS n_rows FROM stg_total_load_raw
UNION ALL
SELECT 'stg_generation_per_type_raw' AS table_name, COUNT(*) AS n_rows FROM stg_generation_per_type_raw;


/* ---------------------------------------------------------------------------------------
   2. INSPECCIÓN DE MUESTRAS (Sanity Check)
   Objetivo: Comprobación visual rápida de las primeras filas para asegurar que los 
   delimitadores del CSV han funcionado correctamente y las columnas están bien alineadas.
--------------------------------------------------------------------------------------- */

SELECT * FROM stg_energy_prices_raw ORDER BY area LIMIT 10;
SELECT * FROM stg_total_load_raw LIMIT 10;
SELECT * FROM stg_generation_per_type_raw LIMIT 10;


/* ---------------------------------------------------------------------------------------
   3. DETECCIÓN DE FECHAS INVÁLIDAS
   Objetivo: Analizar la estructura de la columna `mtu_time`. En los datos de ENTSO-E, 
   la longitud de la cadena de fecha varía debido a los cambios de hora.
--------------------------------------------------------------------------------------- */

-- Comprobamos que todas las filas de mtu_time en stg_energy_prices_raw son no nulas y con la misma longitud 
SELECT 
	LENGTH(mtu_time) AS mtu_length,
	COUNT(LENGTH(mtu_time)) AS n_lenght
FROM 
	stg_energy_prices_raw
GROUP BY mtu_length;

/* ---------------------------------------------------------------------------------------
 --------------------------------------------------------------------------------------- */

-- Comprobamos que todas las filas de mtu_time en stg_total_load_raw son no nulas, pero con diferente longitud
SELECT 
	LENGTH(mtu_time) AS mtu_length,
	COUNT(LENGTH(mtu_time)) AS n_lenght
FROM 
	stg_total_load_raw
GROUP BY 
	mtu_length
ORDER BY mtu_length;


-- Identificamos las filas de mtu_time con diferentes longitudes. Debido a los cambios de hora.
WITH MuestreoPorLongitud AS (
    SELECT 
        mtu_time,
        LENGTH(mtu_time) AS longitud,
        ROW_NUMBER() OVER(PARTITION BY LENGTH(mtu_time) ORDER BY mtu_time) AS fila_num
    FROM stg_total_load_raw
)
SELECT 
    longitud,
    mtu_time
FROM 
	MuestreoPorLongitud
WHERE 
	fila_num <= 5
ORDER BY 
	longitud, fila_num;

/* ---------------------------------------------------------------------------------------
 --------------------------------------------------------------------------------------- */

-- Comprobamos que todas las filas de mtu_time en stg_generation_per_type_raw son no nulas, pero con diferente longitud
SELECT 
	LENGTH(mtu_time) AS mtu_length,
	COUNT(LENGTH(mtu_time)) AS n_lenght
FROM 
	stg_generation_per_type_raw
GROUP BY mtu_length;

-- Identificamos las filas de mtu_time con diferentes longitudes. Debido a los cambios de hora.
WITH MuestreoPorLongitud AS (
    SELECT 
        mtu_time,
        LENGTH(mtu_time) AS longitud,
        ROW_NUMBER() OVER(PARTITION BY LENGTH(mtu_time) ORDER BY mtu_time) AS fila_num
    FROM stg_generation_per_type_raw
)
SELECT 	
	longitud,
	mtu_time
FROM 	
	MuestreoPorLongitud
WHERE 
	fila_num <= 5
ORDER BY 
	longitud, fila_num;

/* ---------------------------------------------------------------------------------------
   4. DETECCIÓN DE IDS O CATEGORÍAS MAL FORMADAS
   Objetivo: Perfilado de las variables categóricas. Esto nos indicará si necesitamos 
   crear lógicas de limpieza (ej. unificar 'BZN|ES' y 'Spain (ES)') en el paso de Core.
--------------------------------------------------------------------------------------- */

-- Comprobamos la columna area en todas las tablas

SELECT 
	DISTINCT area,
	COUNT(*)
FROM 
	stg_energy_prices_raw
GROUP BY
	area
UNION ALL
SELECT 
	'total_rows',
	COUNT(*)
FROM 	
	stg_energy_prices_raw;

-- -----------------------------------------------

SELECT 
	DISTINCT area,
	COUNT(*)
FROM 
	stg_total_load_raw
GROUP BY
	area
UNION ALL
SELECT 
	'total_rows',
	COUNT(*)
FROM 	
	stg_total_load_raw;

-- -----------------------------------------------

SELECT 
	DISTINCT area,
	COUNT(*)
FROM 
	stg_generation_per_type_raw
GROUP BY
	area
UNION ALL
SELECT 
	'total_rows',
	COUNT(*)
FROM 	
	stg_generation_per_type_raw;

-- Comprobamos la columna production_type

SELECT 
	DISTINCT production_type,
	COUNT(*)
FROM
	stg_generation_per_type_raw
GROUP BY 	
	production_type;


/* ---------------------------------------------------------------------------------------
   5. DETECCIÓN DE MÉTRICAS SUCIAS
   Objetivo: Localizar valores no numéricos (letras, guiones '-', blancos) que harían 
   fallar la conversión a DECIMAL en la capa Core.
--------------------------------------------------------------------------------------- */

-- 5.1. Validación en PRECIOS
-- Buscamos valores que no sean estrictamente numéricos (dígitos y punto decimal), 
-- o que estén vacíos/nulos.
SELECT 
    'stg_energy_prices_raw' AS tabla,
    day_ahead_price AS valor_sucio,
    mtu_time
FROM stg_energy_prices_raw
WHERE day_ahead_price IS NULL 
   OR day_ahead_price = ''
   OR day_ahead_price REGEXP '[^0-9.]'; -- Detecta cualquier carácter que NO sea 0-9 o punto
-- Se comprueba que los que aparecen como sucios son valores negativos.


-- 5.2. Validación en DEMANDA
-- Aplicamos la misma lógica a las dos métricas: real y prevista.
SELECT 
    'stg_total_load_raw' AS tabla,
    actual_load,
    forecast_load,
    mtu_time
FROM stg_total_load_raw
WHERE actual_load REGEXP '[^0-9.]' 
   OR forecast_load REGEXP '[^0-9.]'
   OR actual_load = '' 
   OR forecast_load = '';
-- Se comprueba que los datos sucios de forecast_load son a fecha futura. Lo mismo con actual_load


-- 5.3. Validación en GENERACIÓN
SELECT 
    production_type,
    generation_mw,
    mtu_time
FROM stg_generation_per_type_raw
WHERE generation_mw REGEXP '[^0-9.]'
   OR generation_mw IS NULL;
-- Se comprueba que los valores sucios de generation_mw son por fechas futuras

/* ---------------------------------------------------------------------------------------
   6. DETECCIÓN DE DUPLICADOS EXACTOS
   Objetivo: Verificar si el proveedor de datos (ENTSO-E) ha enviado registros duplicados 
   para el mismo bloque horario y granularidad.
--------------------------------------------------------------------------------------- */

SELECT 
	mtu_time, area, production_type, generation_mw, COUNT(*)
FROM 
	stg_generation_per_type_raw
GROUP BY 
	mtu_time, area, production_type, generation_mw
HAVING 
	COUNT(*) > 1;

-- ------------------------------------------------------------------------------------------

SELECT 
	mtu_time, area, actual_load, forecast_load, COUNT(*)
FROM 
	stg_total_load_raw
GROUP BY 
	mtu_time, area, actual_load, forecast_load
HAVING 
	COUNT(*) > 1;

-- ------------------------------------------------------------------------------------------

SELECT 
	mtu_time, area, sequence_status, day_ahead_price, intraday_period, intraday_price,  COUNT(*)
FROM 
	stg_energy_prices_raw
GROUP BY 
	mtu_time, area, sequence_status, day_ahead_price, intraday_period, intraday_price
HAVING 
	COUNT(*) > 1;