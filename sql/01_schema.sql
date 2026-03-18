/* =======================================================================================
   PROYECTO: Data Warehouse Analítico del Mercado Eléctrico Español (ENTSO-E)
   ARCHIVO: 01_schema.sql
   MOTOR: MySQL 8+
   DESCRIPCIÓN: Definición de la estructura del proyecto. Creación de la base de datos, 
                la zona de aterrizaje (Capa Staging) y el modelo en estrella (Capa Core).
======================================================================================= */

-- 1. Creación de la base de datos
CREATE DATABASE IF NOT EXISTS dwh_mercado_electrico_es;
USE dwh_mercado_electrico_es;

/* ---------------------------------------------------------------------------------------
   CAPA 1: STAGING
   Objetivo: Ingesta rápida y segura de los CSV originales de ENTSO-E.
   
   Decisión de diseño: Todo se define como VARCHAR sin restricciones para evitar fallos 
   de importación debidos a formatos de fecha ISO complejos, valores nulos representados 
   con guiones ('-') o cabeceras con caracteres especiales. La limpieza se hará después.
--------------------------------------------------------------------------------------- */

DROP TABLE IF EXISTS stg_energy_prices_raw;
DROP TABLE IF EXISTS stg_total_load_raw;
DROP TABLE IF EXISTS stg_generation_per_type_raw;

-- Tabla para Energy Prices.csv
-- Precio diario e intradiario. Todo en VARCHAR para evitar fallos de ingesta.
CREATE TABLE stg_energy_prices_raw (
    mtu_time VARCHAR(100),
    area VARCHAR(100),
    sequence_status VARCHAR(100),
    day_ahead_price VARCHAR(100),
    intraday_period VARCHAR(100),
    intraday_price VARCHAR(100),
    ingested_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

-- Tabla para Total_load_Day_ahead_Actual.csv
-- Curva de demanda (real vs pronóstico). Todo en VARCHAR.
CREATE TABLE stg_total_load_raw (
	mtu_time VARCHAR(100),
	area VARCHAR(100),
	actual_load VARCHAR(100),
	forecast_load VARCHAR(100),
	ingested_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

-- Tabla para generation_per_type.csv
-- Producción eléctrica desglosada por tecnología. Todo en VARCHAR.
CREATE TABLE stg_generation_per_type_raw (
	mtu_time VARCHAR(100),
	area VARCHAR(100),
	production_type VARCHAR(100),
	generation_mw VARCHAR(100),
	ingested_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);


/* ---------------------------------------------------------------------------------------
   CAPA 2: CORE
   Objetivo: Datos limpios, tipados (DATETIME, DECIMAL), normalizados y con 
             integridad referencial (Primary Keys y Foreign Keys).
--------------------------------------------------------------------------------------- */
-- Borrado en cascada inverso para evitar errores de Foreign Keys al reiniciar el script
DROP TABLE IF EXISTS fct_generation;
DROP TABLE IF EXISTS fct_total_load;
DROP TABLE IF EXISTS fct_energy_prices;
DROP TABLE IF EXISTS dim_production_type;
DROP TABLE IF EXISTS dim_area;
DROP TABLE IF EXISTS dim_date;

/* ---------- TABLAS DE DIMENSIONES (Catálogos) ---------- */

-- Dimensión 1: Tiempo
-- Dimensión temporal analítica. Permite filtrar y agrupar por atributos de calendario (fines de semana, meses, años) sin usar costosas funciones de fecha en tiempo de consulta.
CREATE TABLE dim_date (
    id_date INT PRIMARY KEY,              -- Formato YYYYMMDD (Ej: 20240101)
    full_date DATE NOT NULL UNIQUE,       -- Formato DATE real
    date_year INT NOT NULL,
    date_month INT NOT NULL,
    date_day INT NOT NULL,
    date_day_of_week INT NOT NULL,             -- 1=Lunes, 7=Domingo
    is_weekend BOOLEAN NOT NULL
);

-- Dimensión 2: Área Geográfica
-- Catálogo geográfico. Unifica las nomenclaturas de país o zona de puja (Bidding Zone), preparándola para futura escalabilidad a otros países europeos.
CREATE TABLE dim_area (
    id_area INT PRIMARY KEY AUTO_INCREMENT,
    area_name VARCHAR(50) NOT NULL UNIQUE,
    country_code VARCHAR(10) DEFAULT 'ES'
);

-- Dimensión 3: Tipo de Tecnología de Generación
-- Catálogo maestro de tecnologías de generación (Nuclear, Eólica, Solar, etc.), asegurando una nomenclatura estándar.
CREATE TABLE dim_production_type (
    id_production_type INT PRIMARY KEY AUTO_INCREMENT,
    production_name VARCHAR(100) NOT NULL UNIQUE
);

/* ---------- TABLAS DE HECHOS (Métricas de Negocio) ---------- */

-- Hecho 1: Precios
-- Tabla de hechos transaccional. Registra el precio de casación del mercado eléctrico (EUR/MWh). Grano: 1 fila por Hora y Área.
CREATE TABLE fct_energy_prices (
    id_price BIGINT PRIMARY KEY AUTO_INCREMENT,
    id_date INT NOT NULL,
    start_time DATETIME NOT NULL,
    id_area INT NOT NULL,
    day_ahead_price_eur DECIMAL(10,2) NULL, 
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (id_date) REFERENCES dim_date(id_date),
    FOREIGN KEY (id_area) REFERENCES dim_area(id_area),
    UNIQUE (start_time, id_area) -- Garantiza que no haya precios duplicados en la misma hora
);

-- Hecho 2: Demanda
-- Tabla de hechos que almacena el volumen de demanda eléctrica (MW). Contiene tanto la carga real como el pronóstico para facilitar el cálculo de desviaciones (Forecast Error). Grano: 1 fila por Hora y Área.
CREATE TABLE fct_total_load (
    id_load BIGINT PRIMARY KEY AUTO_INCREMENT,
    id_date INT NOT NULL,
    start_time DATETIME NOT NULL,
    id_area INT NOT NULL,
    actual_load_mw DECIMAL(12,2) NULL,
    forecast_load_mw DECIMAL(12,2) NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (id_date) REFERENCES dim_date(id_date),
    FOREIGN KEY (id_area) REFERENCES dim_area(id_area),
    UNIQUE (start_time, id_area)
);


-- Hecho 3: Generación
-- Tabla de hechos que cuantifica la energía inyectada a la red (MW). Cruza el tiempo, el área y el tipo de tecnología. Grano: 1 fila por Hora, Área y Tecnología.
CREATE TABLE fct_generation (
    id_generation BIGINT PRIMARY KEY AUTO_INCREMENT,
    id_date INT NOT NULL,
    start_time DATETIME NOT NULL,
    id_area INT NOT NULL,
    id_production_type INT NOT NULL,
    generation_mw DECIMAL(12,2) NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (id_date) REFERENCES dim_date(id_date),
    FOREIGN KEY (id_area) REFERENCES dim_area(id_area),
    FOREIGN KEY (id_production_type) REFERENCES dim_production_type(id_production_type),
    UNIQUE (start_time, id_area, id_production_type)
);