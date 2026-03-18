# ⚡ Data Warehouse: Mercado Eléctrico Español (ENTSO-E 2026)

**Motor SQL:** MySQL 8+  
**Autor:** Pedro Andreu Torres 

## 🎯 Objetivo del Proyecto
Este proyecto construye un pipeline de datos analítico (Data Warehouse) basado en la arquitectura ELT para analizar el comportamiento del mercado eléctrico español. Utilizando datos reales de ENTSO-E, el sistema procesa precios, demanda y generación para responder a preguntas estratégicas de negocio sobre transición energética, eficiencia del mercado y fiabilidad del sistema.

---

## 🏗️ Modelo de Datos y Arquitectura ELT

El proyecto sigue un enfoque de tres capas para garantizar la trazabilidad y calidad del dato:

* **1. Capa Staging (`stg_*_raw`):** Zona transitoria diseñada para la ingesta segura de los archivos CSV. Todas las columnas se ingieren como texto (`VARCHAR`) para evitar errores de importación por formatos de fecha o valores nulos inconsistentes (como guiones `-`).
* **2. Capa Core (`dim_*`, `fct_*`):** Capa analítica normalizada en modelo de estrella (Star Schema). Los datos han sido limpiados, transformados a tipos nativos (`DATETIME`, `DECIMAL`) y enlazados mediante integridad referencial.
* **3. Capa Semántica (`vw_*`):** Vistas de negocio desnormalizadas listas para el consumo en herramientas de BI, con KPIs calculados y jerarquías limpias.

---

## 📥 Origen de los Datos (ENTSO-E)

Los datos crudos de este proyecto provienen de la **[ENTSO-E Transparency Platform](https://transparency.entsoe.eu/)**, el portal oficial europeo de datos eléctricos. 

Para replicar este proyecto desde cero, debes descargar los CSV filtrando por el área de España (`Spain / BZN|ES`) en las siguientes rutas del menú:

1. **Precios (`stg_energy_prices_raw`):** Menú *Transmission* > *Day-ahead Prices*.
2. **Demanda (`stg_total_load_raw`):** Menú *Load* > *Total Load - Day Ahead / Actual*.
3. **Generación (`stg_generation_per_type_raw`):** Menú *Generation* > *Actual Generation per Production Type*.

> 💡 **Nota sobre el Dataset de Ejemplo:** En la carpeta `/data` de este repositorio se han incluido archivos CSV de ejemplo correspondientes al año en curso (**2026**) para que puedas probar el pipeline rápidamente. Sin embargo, la arquitectura de este DWH es totalmente dinámica; puedes descargar e ingerir datos de cualquier otro mes, año o rango de fechas sin ningún problema, y el calendario analítico (`dim_date`) se ajustará automáticamente.

---

## 🚀 Instrucciones de Reproducción

Para ejecutar este proyecto de extremo a extremo, sigue estos pasos en estricto orden:

### Paso 1: Creación del Esquema
Ejecuta el archivo `sql/01_schema.sql` en tu motor MySQL. Esto creará la base de datos `dwh_mercado_electrico_es` y las tablas vacías para las capas Staging y Core.

### Paso 2: Carga de Datos RAW (Instrucciones DBeaver)
Importa los CSV de la carpeta `data/` a las tablas `stg_*_raw` usando el asistente de DBeaver. **Atención al mapeo de columnas:**

1. En DBeaver, haz clic derecho sobre la tabla destino (ej. `stg_energy_prices_raw`) > **Import Data** > **CSV**.
2. Asegúrate de que el delimitador es la coma (`,`) y que el sistema reconoce la cabecera.
3. En el paso **Tables mapping**, debes asignar manualmente las cabeceras del CSV a las columnas de la tabla. Por ejemplo:
   * Mapear `"MTU (CET/CEST)"` a `mtu_time`
   * Mapear `"Day-ahead Price [EUR/MWh]"` a `day_ahead_price`
   * *Repite este proceso lógico para los 3 archivos CSV hacia sus respectivas tablas Staging.*
4. Importa todo como texto (`VARCHAR`) sin cambiar tipos de datos en el wizard. La limpieza se hará programáticamente en el siguiente paso.

### Paso 3: Ejecución del Pipeline Analítico
Una vez cargados los datos en Staging, ejecuta los scripts en este orden exacto:
1. `sql/02_load_staging.sql`: Perfilado inicial (auditoría visual y conteos).
2. `sql/03_transform_core.sql`: **Transformación ELT**. Limpia texto, castea tipos y puebla el modelo en estrella.
3. `sql/04_semantic_views.sql`: Creación de la capa semántica y KPIs.
4. `sql/05_analysis_queries.sql`: Ejecución de las consultas de negocio.
5. `sql/06_quality_checks.sql`: Ejecución de los tests de integridad y calidad.
6. `sql/07_advanced_sql.sql`: Instalación de funciones, procedimientos transaccionales y triggers de seguridad.

---

## 📊 Preguntas de Negocio Resueltas
El archivo `05_analysis_queries.sql` responde a 10 cuestiones clave mediante SQL avanzado (CTEs, Window Functions, Fact-to-Fact Joins):

1. **Top 5 Días Negros:** ¿Cuáles fueron los días más caros para el consumidor y qué volatilidad hubo?
2. **Evolución del Pool:** ¿Cómo varió el precio medio y la volatilidad mes a mes (MoM)?
3. **Efecto Fin de Semana:** ¿Existe un ahorro real los fines de semana frente a los días laborables?
4. **Ranking Tecnológico:** ¿Qué fuentes de energía lideraron el mix de generación y con qué cuota?
5. **Efecto Orden de Mérito:** ¿Una cuota renovable alta (>60%) hunde realmente los precios del mercado?
6. **Hito de Sostenibilidad:** ¿Cuál fue el día récord de penetración verde y cómo se desglosó?
7. **Días Sucios:** ¿Qué días dependió el país peligrosamente (>30%) de la quema de combustibles fósiles?
8. **Curva de Carga vs. Precio:** ¿A qué horas del día se tensa más el sistema económico y eléctrico?
9. **Calidad del Pronóstico:** ¿En qué franjas horarias se equivoca más el operador al predecir la demanda?
10. **La Curva de Pato (Intermitencia):** ¿Logra la energía eólica cubrir el hueco que deja la solar al anochecer?

---

## ✅ Checklist de Calidad de Datos
El script `06_quality_checks.sql` certifica la salud del DWH validando:
* **Completitud:** Ausencia de nulos en Primary y Foreign Keys que romperían los modelos semánticos.
* **Unicidad:** Ausencia de duplicados de negocio en el mismo grano horario/tecnológico.
* **Integridad Referencial:** Control de orfandad (búsqueda de filas en Fact Tables sin su Dimensión correspondiente).
* **Validez de Negocio:** Detección de precios fuera del rango regulatorio del mercado europeo (límites de -500€ a 4000€) y MW anómalos.
* **Consistencia Temporal:** Verificación de que el scope de fechas cargado se mantiene dentro de los límites del proyecto.

---

## ⚠️ Supuestos y Límites del Dataset

### Supuestos aplicados:
* Se asume que el código de zona `BZN|ES` equivale exactamente a la métrica agregada del área geográfica `Spain (ES)`.
* En la categorización semántica, se asume que tecnologías como "Wind Onshore" y "Solar" son estrictamente renovables, mientras que la "Nuclear" se ha agrupado bajo "Baja en Carbono" (no fósil, pero no renovable).
* Los valores faltantes indicados como guiones (`-`) o `n/a` en los CSV originales se han interpretado y tratado como verdaderos `NULL` de base de datos para no alterar los cálculos de promedios (AVG).

### 🌍 Escalabilidad Multi-País (Feature):
Aunque el análisis actual está centrado en España, **el pipeline está diseñado para escalar a cualquier país europeo**. Si se descargan los CSVs de otras zonas de puja (ej. Francia, Portugal o Alemania), solo es necesario adaptar ligeramente el bloque de inserción de `dim_area` en el archivo `03_transform_core.sql` para mapear los nuevos códigos:

```sql
CASE 
    WHEN area = 'BZN|ES' THEN 'Spain (ES)'
    WHEN area = 'BZN|FR' THEN 'France (FR)'  -- Ejemplo de escalabilidad
    WHEN area = 'BZN|PT' THEN 'Portugal (PT)'
    ELSE area 
END AS area_standard