/* ==========================================================================================
   PROYECTO: Data Warehouse Analítico del Mercado Eléctrico Español (ENTSO-E)
   ARCHIVO: 07_advanced_sql.sql
   DESCRIPCIÓN: Implementación de lógica programable y SQL Avanzado.
========================================================================================== */

USE dwh_mercado_electrico_es;

/* ---------------------------------------------------------------------------------------
   1. FUNCTION: fn_calc_share_pct
   Caso de Uso: En el sector eléctrico es constante el cálculo de "Cuotas de Mercado" 
   o "Mix de Generación". Esta función centraliza el cálculo porcentual, haciéndolo 
   reutilizable para cualquier vista futura y, lo más importante, inmune a errores 
   fatales de división por cero.
--------------------------------------------------------------------------------------- */
DELIMITER $$

DROP FUNCTION IF EXISTS fn_calc_share_pct$$
CREATE FUNCTION fn_calc_share_pct(p_actual DECIMAL(18,4), p_total DECIMAL(18,4))
RETURNS DECIMAL(10,2)
DETERMINISTIC
BEGIN
    -- Si el total es 0 o nulo, devolvemos 0 en lugar de romper la consulta analítica
    IF p_total IS NULL OR p_total = 0 THEN
        RETURN 0.00;
    END IF;
    
    RETURN ROUND((p_actual / p_total) * 100, 2);
END$$

DELIMITER ;


/* ---------------------------------------------------------------------------------------
   2. PROCEDURE (TRANSACCIONAL): sp_safe_delete_date
   Caso de Uso: Mantenimiento seguro. Si descubrimos que los datos de un día 
   (ej. 2026-01-15) son erróneos desde el origen, este procedimiento borra 
   los registros de las 3 tablas de hechos de una sola vez garantizando la consistencia.
--------------------------------------------------------------------------------------- */
DELIMITER $$

DROP PROCEDURE IF EXISTS sp_safe_delete_date$$
CREATE PROCEDURE sp_safe_delete_date(IN p_id_date INT)
BEGIN
    -- Declaramos el manejador de errores: Si algo falla, deshace todo (ROLLBACK)
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'Error durante el borrado. Se ha ejecutado ROLLBACK para proteger el Core.';
    END;

    -- Iniciamos la transacción segura
    START TRANSACTION;

        -- Borramos en cascada manual de las 3 tablas de hechos para ese día específico
        DELETE FROM fct_energy_prices WHERE id_date = p_id_date;
        DELETE FROM fct_total_load WHERE id_date = p_id_date;
        DELETE FROM fct_generation WHERE id_date = p_id_date;

    -- Si las 3 sentencias anteriores funcionan sin error, confirmamos los cambios de forma definitiva
    COMMIT;
    
    -- Mensaje de éxito para el administrador
    SELECT CONCAT('Los datos del día ', p_id_date, ' han sido eliminados correctamente del Core.') AS resultado;
END$$

DELIMITER ;


/* ---------------------------------------------------------------------------------------
   3. TRIGGER: trg_validate_market_price
   Caso de Uso: Cortafuegos de Calidad de Datos (Data Quality Firewall). 
   Garantiza que ningún error de la API origen (ej. un sensor roto que mande 99999 MW) 
   corrompa el histórico. El mercado eléctrico tiene límites físicos y regulatorios; 
   este trigger los hace cumplir a nivel de base de datos antes de que el dato se guarde.
--------------------------------------------------------------------------------------- */
DELIMITER $$

DROP TRIGGER IF EXISTS trg_validate_market_price$$
CREATE TRIGGER trg_validate_market_price
BEFORE INSERT ON fct_energy_prices
FOR EACH ROW
BEGIN
    -- Si el precio es absurdamente alto (error de sensor o API), bloqueamos la inserción
    IF NEW.day_ahead_price_eur > 5000 THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'Error: Precio fuera de rango de mercado (máx 5000). Revisa el origen.';
    END IF;
    
    -- Los precios negativos son posibles en el mercado, pero no menores a -500 según regulación
    IF NEW.day_ahead_price_eur < -500 THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'Error: Precio negativo excesivo (mín -500).';
    END IF;
END$$

DELIMITER ;


/* ---------------------------------------------------------------------------------------
   4. SMOKE TESTS (Pruebas de Humo)
   Objetivo: Demostrar que los objetos programables creados arriba funcionan correctamente.
--------------------------------------------------------------------------------------- */

-- Probar función: 50 MW sobre un total de 200 MW (Debería devolver 25.00)
SELECT fn_calc_share_pct(50, 200) AS ejemplo_share_25_pct;

-- Probar procedimiento transaccional: Simulamos el borrado de un día ficticio/futuro 
-- (Si el día no existe, no borra nada, pero la transacción se ejecuta correctamente)
CALL sp_safe_delete_date(20261231);

-- Probar trigger (ESTA QUERY DEBERÍA FALLAR Y LANZAR EL MENSAJE DE ERROR DEFINIDO ARRIBA):
INSERT INTO fct_energy_prices (id_date, id_area, start_time, day_ahead_price_eur) 
VALUES (20260101, 1, '2026-01-01 10:00:00', 99999.00);