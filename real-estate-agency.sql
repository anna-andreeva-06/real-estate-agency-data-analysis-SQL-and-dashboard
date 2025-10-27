-- Анализ был проведен в СУБД PostgreSQL.

-- Задача 1: Время активности объявлений
-- Шаг 1: Определяем границы аномалий (выбросы) по значению перцентилей
WITH limits AS (
    SELECT
        PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY total_area) AS total_area_limit,
        PERCENTILE_DISC(0.99) WITHIN GROUP (ORDER BY rooms) AS rooms_limit,
        PERCENTILE_DISC(0.99) WITHIN GROUP (ORDER BY balcony) AS balcony_limit,
        PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY ceiling_height) AS ceiling_height_limit_h,
        PERCENTILE_CONT(0.01) WITHIN GROUP (ORDER BY ceiling_height) AS ceiling_height_limit_l
    FROM real_estate.flats
),
-- Шаг 2: Фильтруем id записей без аномалий, сохраняя пропуски (NULL) для rooms, balcony, ceiling_height
filtered_id AS(
    SELECT id
    FROM real_estate.flats
    WHERE
        total_area < (SELECT total_area_limit FROM limits)
        AND (rooms < (SELECT rooms_limit FROM limits) OR rooms IS NULL)
        AND (balcony < (SELECT balcony_limit FROM limits) OR balcony IS NULL)
        AND ((ceiling_height < (SELECT ceiling_height_limit_h FROM limits)
            AND ceiling_height > (SELECT ceiling_height_limit_l FROM limits)) OR ceiling_height IS NULL)
    ),
-- Шаг 3: Подготавливаем данные, соединяя таблицы, создавая категории региона и активности, фильтруя по годам и городам
data_prepared AS (
    SELECT 
        a.id,
        a.first_day_exposition,
        a.days_exposition,
        a.last_price,
        f.total_area,
        f.rooms,
        f.balcony,
        f.ceiling_height,
        f.floor,
        c.city,
        t.type,
        -- Создаём категорию региона: Санкт-Петербурга, ЛенОбл для других городов
        CASE 
            WHEN c.city = 'Санкт-Петербург' THEN 'Санкт-Петербург' 
            ELSE 'ЛенОбл' 
        END AS region,
        -- Создаём категории по дням активности объявления
        CASE 
            WHEN a.days_exposition IS NULL THEN 'active' -- Активные объявления
            WHEN a.days_exposition BETWEEN 1 AND 30 THEN '1-30 days'
            WHEN a.days_exposition BETWEEN 31 AND 90 THEN '31-90 days'
            WHEN a.days_exposition BETWEEN 91 AND 180 THEN '91-180 days'
            WHEN a.days_exposition >= 181 THEN '181+ days'
            ELSE 'active' -- На случай некорректных значений
        END AS activity_category,
        -- Рассчитываем стоимость квадратного метра
        (a.last_price / f.total_area)::numeric AS price_per_sqm,
        -- Флаг для квартир-студий (rooms = 0)
        CASE WHEN f.rooms = 0 THEN 1 ELSE 0 END AS is_studio
    FROM real_estate.advertisement a
    INNER JOIN filtered_id USING (id)                                   -- Фильтрация аномалий на этапе JOIN
    INNER JOIN real_estate.flats f USING (id)                           -- исправила ON на USING
    INNER JOIN real_estate.city c USING (city_id) 
    INNER JOIN real_estate.type t USING (type_id) 
    WHERE 
        t.type = 'город' -- Ограничиваемся городами
        AND EXTRACT(YEAR FROM a.first_day_exposition) BETWEEN 2015 AND 2018 -- Годы 2015–2018
)
-- Шаг 4: Группируем данные по региону и категории активности, рассчитываем статистики
SELECT 
    region,
    activity_category,
    COUNT(*) AS "number_of_ads", -- Количество объявлений в категории
    ROUND(COUNT(*)::numeric / SUM(COUNT(*)) OVER (PARTITION BY region) * 100, 2) AS "share_in_region, %", -- Доля объявлений в % по региону
    ROUND(AVG(price_per_sqm)::numeric, 2) AS "avg_Price", -- Средняя стоимость квадратного метра
    ROUND(AVG(total_area)::numeric, 2) AS "avg_area", -- Средняя площадь
    PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY rooms) AS "median_rooms", -- Медиана количества комнат
    PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY balcony) AS "median_balcony", -- Медиана количества балконов
    PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY floor) AS "median_floor", -- Медиана этажности
    ROUND(AVG(rooms)::numeric, 2) AS "avg_rooms", -- Среднее количество комнат
    ROUND(AVG(ceiling_height)::numeric, 2) AS "avg_ceiling_height" -- Средняя высота потолков
FROM data_prepared
GROUP BY region, activity_category
ORDER BY region, 
         CASE activity_category
             WHEN '1-30 days' THEN 1
             WHEN '31-90 days' THEN 2
             WHEN '91-180 days' THEN 3
             WHEN '181+ days' THEN 4
             WHEN 'non category' THEN 5
         END;



-- Задача 2: Сезонность объявлений
-- Шаг 1. Определим аномальные значения (выбросы) по значению перцентилей:
WITH limits AS (
    SELECT
        PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY total_area) AS total_area_limit,
        PERCENTILE_DISC(0.99) WITHIN GROUP (ORDER BY rooms) AS rooms_limit,
        PERCENTILE_DISC(0.99) WITHIN GROUP (ORDER BY balcony) AS balcony_limit,
        PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY ceiling_height) AS ceiling_height_limit_h,
        PERCENTILE_CONT(0.01) WITHIN GROUP (ORDER BY ceiling_height) AS ceiling_height_limit_l
    FROM real_estate.flats
),
-- Шаг 2. Найдём id объявлений, которые не содержат выбросы, также оставим пропущенные данные:
filtered_id AS(
    SELECT id
    FROM real_estate.flats
    WHERE
        total_area < (SELECT total_area_limit FROM limits)
        AND (rooms < (SELECT rooms_limit FROM limits) OR rooms IS NULL)
        AND (balcony < (SELECT balcony_limit FROM limits) OR balcony IS NULL)
        AND ((ceiling_height < (SELECT ceiling_height_limit_h FROM limits)
            AND ceiling_height > (SELECT ceiling_height_limit_l FROM limits)) OR ceiling_height IS NULL)
    ),
-- Шаг 3: Создадим CTE для объявлений за 2015–2018 годы с месяцем публикации и снятия
ad_dates AS (
    SELECT 
        a.id,
        EXTRACT(YEAR FROM a.first_day_exposition) AS year_exposition,
        EXTRACT(MONTH FROM a.first_day_exposition) AS month_exposition,
        -- Снятие: если days_exposition есть — считаем дату снятия
        CASE 
            WHEN a.days_exposition IS NOT NULL 
            THEN EXTRACT(YEAR FROM (a.first_day_exposition + INTERVAL '1 day' * a.days_exposition)) 
            END AS year_removal,
        CASE 
            WHEN a.days_exposition IS NOT NULL 
            THEN EXTRACT(MONTH FROM (a.first_day_exposition + INTERVAL '1 day' * a.days_exposition)) 
            END AS month_removal,
        a.last_price / f.total_area AS price_per_sqm,
        f.total_area
    FROM real_estate.advertisement a
    INNER JOIN filtered_id USING(id)                                   -- Фильтрация аномалий на этапе JOIN
    INNER JOIN real_estate.flats f USING(id)                           -- исправила ON на USING
    INNER JOIN real_estate.city c USING(city_id) 
    INNER JOIN real_estate.type t USING(type_id) 
    WHERE 
        t.type = 'город' -- Ограничиваемся городами
        AND EXTRACT(YEAR FROM a.first_day_exposition) BETWEEN 2015 AND 2018 -- Годы 2015–2018
), -- Условие days_exposition IS NOT NULL удалила
-- Шаг 4: Агрегация по месяцам публикации
publication_stats AS (
    SELECT 
        year_exposition AS year,
        month_exposition AS month,
        TO_CHAR(TO_DATE(month_exposition::TEXT, 'MM'), 'Month') AS month_name,  -- January, February...
        'Publication' AS event_type,
		COUNT(*) AS ad_count,
        ROUND(AVG(price_per_sqm)::numeric, 2) AS avg_price_per_sqm,
        ROUND(AVG(total_area)::numeric, 2) AS avg_total_area
    FROM ad_dates
    GROUP BY year_exposition, month_exposition
),
-- Шаг 5: Агрегация по месяцам снятия
removal_stats AS (
    SELECT 
        year_removal AS year,
        month_removal AS month,
        TO_CHAR(TO_DATE(month_removal::TEXT, 'MM'), 'Month') AS month_name,     -- January, February...
        'Removal' AS event_type,
        COUNT(*) AS ad_count,
        ROUND(AVG(price_per_sqm)::numeric, 2) AS avg_price_per_sqm,
        ROUND(AVG(total_area)::numeric, 2) AS avg_total_area
    FROM ad_dates
    WHERE year_removal BETWEEN 2015 AND 2018 -- Ограничиваем полные годы для снятия
    GROUP BY year_removal, month_removal
),
-- Шаг 6: Подсчитаем общее количество объявлений для доли
total_ads AS (
    SELECT COUNT(*) AS total_count
    FROM ad_dates
),
-- Шаг 7: Объединяем статистику по публикациям и снятиям, добавляем долю и рейтинг
final_stats AS (
    SELECT 
        year,
        month,
        month_name,
        event_type,
        ad_count,
        ROUND((ad_count::numeric / (SELECT total_count FROM total_ads) * 100)::numeric, 2) AS ad_share,
        DENSE_RANK() OVER (PARTITION BY year, event_type ORDER BY ad_count DESC) AS month_rank,
        avg_price_per_sqm,
        avg_total_area
    FROM (
        SELECT year, month, month_name, event_type, ad_count, avg_price_per_sqm, avg_total_area
        FROM publication_stats
        UNION ALL
        SELECT year, month, month_name, event_type, ad_count, avg_price_per_sqm, avg_total_area
        FROM removal_stats
    ) combined
)
-- Шаг 8: Выводим результат с переведёнными названиями полей, сортируя по году, месяцу и типу события
SELECT 
    year,
    month_name,
    event_type,
    ad_count,
    ad_share AS "ad_share, %",
    month_rank,
    avg_price_per_sqm,
    avg_total_area
FROM final_stats
ORDER BY year, month, event_type;
