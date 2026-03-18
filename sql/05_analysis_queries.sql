/* ==========================================================================================
   PROYECTO: Data Warehouse Analítico del Mercado Eléctrico Español (ENTSO-E)
   ARCHIVO: 05_analysis_queries.sql
   DESCRIPCIÓN: Explotación de la base de datos para responder a preguntas de negocio.
==========================================================================================*/

USE dwh_mercado_electrico_es;

/* ---------------------------------------------------------------------------------------
   1. TOP 5 DE "DÍAS NEGROS" (Impacto en el Consumidor)
   Objetivo: ¿Cuáles han sido los 5 días de 2026 con el precio medio más caro y qué volatilidad hubo?
--------------------------------------------------------------------------------------- */
SELECT
	fecha,
	precio_medio_eur,
	volatilidad_eur
FROM
	vw_daily_market_metrics
ORDER BY 	
	precio_medio_eur DESC
LIMIT 5;


/* ---------------------------------------------------------------------------------------
   2. EVOLUCIÓN DEL "POOL" ELÉCTRICO (Análisis MoM - Month over Month)
   Objetivo: ¿Cómo ha variado el precio medio y la volatilidad mes a mes durante el año?
--------------------------------------------------------------------------------------- */
SELECT 
	anio,
	MONTHNAME(fecha) AS mes_n,
	ROUND(AVG(precio_medio_eur), 2) AS precio_medio,
	ROUND(AVG(volatilidad_eur), 2) AS volatilidad_media,
	SUM(CASE 
        WHEN precio_medio_eur > (SELECT AVG(precio_medio_eur) FROM vw_daily_market_metrics) THEN 1 
        	ELSE 0 
    	END) AS dias_sobre_media_anual,
    ROUND((AVG(precio_medio_eur) - LAG(AVG(precio_medio_eur)) OVER (ORDER BY anio, mes)) / LAG(AVG(precio_medio_eur)) OVER (ORDER BY anio, mes) * 100, 2) AS variacion_mom_pct
FROM vw_daily_market_metrics
GROUP BY anio, mes, mes_n
ORDER BY anio, mes;


/* ---------------------------------------------------------------------------------------
   3. EL EFECTO FIN DE SEMANA (Análisis de Ahorro)
   Objetivo: ¿Existe un ahorro real en el precio de la energía los fines de semana frente a laborables?
--------------------------------------------------------------------------------------- */
SELECT 
    CASE 
        WHEN d.is_weekend = 1 THEN 'FIN DE SEMANA (Sáb-Dom)' 
        ELSE 'DÍA LABORABLE (Lun-Vie)' 
    END AS tipo_dia,
    ROUND(AVG(v.precio_medio_eur), 2) AS precio_medio_eur,
    ROUND(AVG(v.precio_min_eur), 2) AS suelo_precio_medio,
    ROUND(AVG(v.precio_max_eur - v.precio_min_eur), 2) AS margen_intra_diario,
    ROUND(
        (AVG(v.precio_medio_eur) - (
            SELECT AVG(v2.precio_medio_eur) 
            FROM vw_daily_market_metrics v2
            JOIN dim_date d2 ON v2.fecha = d2.full_date
            WHERE d2.is_weekend = 0
        )) 
        / (
            SELECT AVG(v2.precio_medio_eur) 
            FROM vw_daily_market_metrics v2
            JOIN dim_date d2 ON v2.fecha = d2.full_date
            WHERE d2.is_weekend = 0
        ) * 100,  2) AS diferencia_respecto_laborable_pct
FROM vw_daily_market_metrics v
JOIN dim_date d ON v.fecha = d.full_date
GROUP BY d.is_weekend
ORDER BY d.is_weekend DESC;


/* ---------------------------------------------------------------------------------------
   4. RANKING DE TECNOLOGÍAS (Liderazgo y Cuota de Mercado)
   Objetivo: Determinar la jerarquía de las fuentes de energía y su peso porcentual (GWh).
--------------------------------------------------------------------------------------- */
WITH generacion_por_tecnologia AS (
    SELECT 
        p.production_name AS tecnologia,
        SUM(f.generation_mw) / 1000 AS energia_gwh
    FROM fct_generation f
    INNER JOIN dim_production_type p ON f.id_production_type = p.id_production_type
    INNER JOIN dim_area a ON f.id_area = a.id_area
    WHERE a.area_name = 'Spain (ES)'
    GROUP BY p.production_name
),
total_nacional AS (
    SELECT SUM(energia_gwh) AS gwh_totales_pais FROM generacion_por_tecnologia
)
SELECT 
    RANK() OVER (ORDER BY gt.energia_gwh DESC) AS posicion_ranking,
    gt.tecnologia,
    ROUND(gt.energia_gwh, 2) AS total_generado_gwh,
    ROUND((gt.energia_gwh / tn.gwh_totales_pais) * 100, 2) AS cuota_mix_pct
FROM generacion_por_tecnologia gt
CROSS JOIN total_nacional tn
ORDER BY posicion_ranking ASC;


/* ---------------------------------------------------------------------------------------
   5. EL EFECTO ORDEN DE MÉRITO (Correlación Renovables-Precio)
   Objetivo: Validar la hipótesis de si una cuota renovable > 60% reduce el precio del pool.
--------------------------------------------------------------------------------------- */
WITH generacion_horaria AS (
    SELECT 
        g.start_time,
        g.id_area,
        SUM(g.generation_mw) AS total_mw,
        SUM(CASE 
            WHEN p.production_name IN ('Biomass', 'Hydro Run-of-river and pondage', 
                                     'Hydro Water Reservoir', 'Solar', 'Wind Onshore', 
                                     'Wind Offshore', 'Other renewable') 
            THEN g.generation_mw ELSE 0 
        END) AS renovable_mw
    FROM fct_generation g
    INNER JOIN dim_production_type p ON g.id_production_type = p.id_production_type
    GROUP BY g.start_time, g.id_area
),
share_y_precios AS (
    SELECT 
        gh.start_time,
        (gh.renovable_mw / NULLIF(gh.total_mw, 0)) * 100 AS pct_renovable,
        fp.day_ahead_price_eur AS precio
    FROM generacion_horaria gh
    INNER JOIN fct_energy_prices fp ON gh.start_time = fp.start_time 
                                   AND gh.id_area = fp.id_area
)
SELECT 
    CASE 
        WHEN pct_renovable > 60 THEN 'ALTA (> 60%)'
        WHEN pct_renovable BETWEEN 30 AND 60 THEN 'MEDIA (30-60%)'
        ELSE 'BAJA (< 30%)'
    END AS tramo_renovable,
    COUNT(*) AS total_horas_registradas,
    ROUND(AVG(precio), 2) AS precio_medio_pool_eur,
    ROUND(MIN(precio), 2) AS precio_minimo_detectado,
    ROUND(MAX(precio), 2) AS precio_maximo_detectado
FROM share_y_precios
GROUP BY 1
ORDER BY precio_medio_pool_eur DESC;


/* ---------------------------------------------------------------------------------------
   6. HITO DE SOSTENIBILIDAD (El día récord)
   Objetivo: Identificar el día exacto con mayor penetración verde y su desglose tecnológico.
--------------------------------------------------------------------------------------- */
WITH cuota_diaria AS (
    SELECT 
        f.id_date,
        SUM(f.generation_mw) AS total_dia,
        SUM(CASE 
            WHEN p.production_name IN ('Biomass', 'Hydro Run-of-river and pondage', 
                                     'Hydro Water Reservoir', 'Solar', 'Wind Onshore', 
                                     'Wind Offshore', 'Other renewable') 
            THEN f.generation_mw ELSE 0 
        END) AS renovable_dia
    FROM fct_generation f
    INNER JOIN dim_production_type p ON f.id_production_type = p.id_production_type
    GROUP BY f.id_date
),
dia_record AS (
    SELECT 
        id_date,
        (renovable_dia / NULLIF(total_dia, 0)) * 100 AS porcentaje_record
    FROM cuota_diaria
    ORDER BY porcentaje_record DESC
    LIMIT 1
)
SELECT 
    d.full_date AS fecha_del_hito,
    p.production_name AS tecnologia,
    ROUND(SUM(f.generation_mw), 2) AS mw_producidos,
    ROUND(dr.porcentaje_record, 2) AS cuota_total_del_dia_pct
FROM fct_generation f
INNER JOIN dim_date d ON f.id_date = d.id_date
INNER JOIN dim_production_type p ON f.id_production_type = p.id_production_type
INNER JOIN dia_record dr ON f.id_date = dr.id_date
GROUP BY d.full_date, p.production_name, dr.porcentaje_record
ORDER BY mw_producidos DESC;


/* ---------------------------------------------------------------------------------------
   7. DÍAS SUCIOS (Dependencia de Fósiles)
   Objetivo: Listar y rankear los días de 2026 que superaron el umbral crítico (>30%) de quema fósil.
--------------------------------------------------------------------------------------- */
WITH mix_diario AS (
    SELECT 
        d.full_date AS fecha,
        SUM(f.generation_mw) AS total_dia,
        SUM(CASE 
            WHEN p.production_name LIKE 'Fossil%' OR p.production_name = 'Other' 
            THEN f.generation_mw ELSE 0 
        END) AS fosil_dia
    FROM fct_generation f
    INNER JOIN dim_production_type p ON f.id_production_type = p.id_production_type
    INNER JOIN dim_date d ON f.id_date = d.id_date
    GROUP BY d.full_date
),
dias_con_ranking AS (
    SELECT 
        fecha,
        ROUND((fosil_dia / NULLIF(total_dia, 0)) * 100, 2) AS pct_fosil,
        RANK() OVER (ORDER BY (fosil_dia / NULLIF(total_dia, 0)) DESC) AS ranking_emisiones
    FROM mix_diario
)
SELECT 
    ranking_emisiones,
    fecha,
    pct_fosil,
    CASE 
        WHEN pct_fosil > 50 THEN 'CRÍTICO: Dependencia Extrema'
        ELSE 'ALTO: Supera umbral 30%'
    END AS estado_alerta
FROM dias_con_ranking
WHERE pct_fosil > 30
ORDER BY pct_fosil DESC;


/* ---------------------------------------------------------------------------------------
   8. ANÁLISIS DE LA CURVA DE CARGA (Demanda vs Precio)
   Objetivo: Identificar las horas de mayor tensión en el sistema y su impacto económico.
--------------------------------------------------------------------------------------- */
WITH perfil_horario_sistema AS (
    SELECT 
        HOUR(l.start_time) AS hora_dia,
        l.actual_load_mw AS demanda,
        p.day_ahead_price_eur AS precio
    FROM fct_total_load l
    INNER JOIN fct_energy_prices p ON l.start_time = p.start_time 
                                  AND l.id_area = p.id_area
    INNER JOIN dim_area a ON l.id_area = a.id_area
    WHERE a.area_name = 'Spain (ES)'
)
SELECT 
    hora_dia,
    ROUND(AVG(demanda), 2) AS demanda_media_mw,
    ROUND(MAX(demanda), 2) AS demanda_pico_max_mw,
    ROUND(AVG(precio), 2) AS precio_medio_eur,
    ROUND(AVG(precio) / (AVG(demanda) / 1000), 2) AS indice_coste_demanda
FROM perfil_horario_sistema
GROUP BY hora_dia
ORDER BY demanda_media_mw DESC;


/* ---------------------------------------------------------------------------------------
   9. DETECCIÓN DE ERRORES CRÍTICOS (Fiabilidad del Operador)
   Objetivo: ¿En qué franjas del día se cometen los mayores errores de previsión de demanda?
--------------------------------------------------------------------------------------- */
WITH auditoria_pronostico AS (
    SELECT 
        CASE 
            WHEN HOUR(f.start_time) BETWEEN 0 AND 5 THEN '1. MADRUGADA'
            WHEN HOUR(f.start_time) BETWEEN 6 AND 11 THEN '2. MAÑANA'
            WHEN HOUR(f.start_time) BETWEEN 12 AND 17 THEN '3. TARDE'
            WHEN HOUR(f.start_time) BETWEEN 18 AND 23 THEN '4. NOCHE'
        END AS franja_horaria,
        f.actual_load_mw AS demanda_real, 
        f.forecast_load_mw AS demanda_prevista, 
        -- Cálculo del Error Porcentual Absoluto (APE)
        ABS(f.actual_load_mw - f.forecast_load_mw) / NULLIF(f.actual_load_mw, 0) * 100 AS error_pct
    FROM fct_total_load f
    INNER JOIN dim_area a ON f.id_area = a.id_area
    WHERE a.area_name = 'Spain (ES)'
)
SELECT 
    franja_horaria,
    ROUND(AVG(error_pct), 2) AS error_medio_mape,
    COUNT(*) AS total_horas_analizadas,
    SUM(CASE WHEN error_pct > 10 THEN 1 ELSE 0 END) AS incidencias_criticas,
    ROUND(SUM(CASE WHEN error_pct > 10 THEN 1 ELSE 0 END) * 100.0 / COUNT(*), 2) AS ratio_fallo_pct
FROM auditoria_pronostico
GROUP BY franja_horaria
ORDER BY error_medio_mape DESC;


/* ---------------------------------------------------------------------------------------
   10. ANÁLISIS DE INTERMITENCIA (El Relevo Solar-Eólico)
   Objetivo: Evaluar si la eólica es capaz de cubrir el "hueco" que deja la solar al atardecer.
--------------------------------------------------------------------------------------- */
WITH comparativa_renovable AS (
    SELECT 
        HOUR(f.start_time) AS hora,
        ROUND(AVG(CASE WHEN p.production_name = 'Solar' THEN f.generation_mw ELSE 0 END), 2) AS media_solar_mw,
        ROUND(AVG(CASE WHEN p.production_name = 'Wind Onshore' THEN f.generation_mw ELSE 0 END), 2) AS media_eolica_mw
    FROM fct_generation f
    INNER JOIN dim_production_type p ON f.id_production_type = p.id_production_type
    INNER JOIN dim_area a ON f.id_area = a.id_area
    WHERE a.area_name = 'Spain (ES)'
      AND HOUR(f.start_time) BETWEEN 16 AND 23
    GROUP BY HOUR(f.start_time)
)
SELECT 
    hora,
    media_solar_mw,
    media_eolica_mw,
    ROUND(media_eolica_mw / NULLIF(media_solar_mw, 0), 2) AS ratio_relevo,
    CASE 
        WHEN hora BETWEEN 19 AND 22 THEN 'TRAMO CRÍTICO: ATARDECER'
        ELSE 'Tramo Control'
    END AS contexto
FROM comparativa_renovable
ORDER BY hora ASC;
