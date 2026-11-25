-- =====================================================================
-- 02_clean_views.sql : 1단계 처리 결정을 반영한 '정제 뷰'
-- ---------------------------------------------------------------------
-- 원본 테이블은 그대로 두고, 결정 사항은 뷰(VIEW)로만 반영한다.
--   → 원본을 고치지 않으니 결정을 바꾸고 싶으면 이 파일만 고쳐 다시 실행하면 된다.
-- 결정 내용과 근거: docs/notes_ko/data_quality_log.md 의 'C. 결정 사항'
--
-- 실행 순서: python scripts/load_db.py  (DB를 새로 만들면 뷰도 사라짐)
--         → python scripts/run_sql.py sql/02_clean_views.sql
--
-- 만드는 뷰 (위에서부터 차례로 앞의 뷰를 사용한다)
--   v_review_per_order : 주문당 대표 리뷰 1개         (1행 = 리뷰 있는 주문 1건)
--   v_orders_clean     : 분석 기간 내 주문 + 결과 플래그 (1행 = 주문 1건)
--   v_seller_orders    : 셀러 1명짜리 주문만, 셀러 단위 (1행 = 셀러-주문 1건)
--   v_items_clean      : 품목 + 영문 카테고리        (1행 = 주문 품목 1건)
--
-- 플래그 규칙: 해당 없음은 0이 아니라 NULL로 둔다.
--   예) 지연 판정 대상이 아닌 주문(취소 등)의 is_late 는 NULL.
--   AVG(), SUM() 은 NULL을 건너뛰므로 AVG(is_late) 가 곧 '판정 대상 중 지연률'이 된다.
-- =====================================================================


-- [V1] 주문당 대표 리뷰 (결정 1: 가장 늦게 응답한 리뷰)
-- ROW_NUMBER(): 주문마다 리뷰에 순번을 매긴다. 가장 늦게 응답한 리뷰가 1번.
--   응답 시각이 같으면 review_id 순으로 정해 매번 같은 결과가 나오게 한다.
-- COUNT(*) OVER (PARTITION BY order_id): 행을 줄이지 않고 주문별 리뷰 개수를 옆에 붙인다.
DROP VIEW IF EXISTS v_review_per_order;
CREATE VIEW v_review_per_order AS
WITH ranked AS (
    SELECT order_id,
           review_score,
           ROW_NUMBER() OVER (PARTITION BY order_id
                              ORDER BY review_answer_timestamp DESC, review_id) AS rn,
           COUNT(*)     OVER (PARTITION BY order_id) AS n_reviews
    FROM order_reviews
)
SELECT order_id,
       review_score,
       n_reviews
FROM ranked
WHERE rn = 1;


-- [V2] 정제된 주문 (주문 1건 = 1행)
-- 결정 8: 구매월 2017-01 ~ 2018-08 만 남긴다.
-- 결정 7: 취소 = canceled + unavailable.
-- 결정 5: 상태를 믿는다. (canceled인데 수령일이 있는 6건은 취소로 처리, 지연 판정 제외)
-- 결정 3: 지연 판정 대상 = delivered + 수령일 있음 + 명백한 날짜 오류 없음
--         (명백한 오류: 고객 수령 < 택배 인계, 또는 택배 인계 < 구매)
-- 결정 4: 지연은 '날짜' 단위로 비교. delay_days = 수령일 - 예상 도착일 (일)
--         음수 = 일찍 도착, 0 = 예상일 당일, 양수 = 지연
-- 결정 1·2: 리뷰 점수는 V1의 대표 리뷰. 리뷰가 없으면 NULL → 리뷰 지표의 분모에서 자동 제외.
-- n_sellers: 결정 6(셀러 여러 명 주문 처리)에 쓰려고 붙여 둔다. 품목 없는 주문은 0.
DROP VIEW IF EXISTS v_orders_clean;
CREATE VIEW v_orders_clean AS
WITH sellers_per_order AS (
    SELECT order_id, COUNT(DISTINCT seller_id) AS n_sellers
    FROM order_items
    GROUP BY order_id
),
base AS (
    SELECT o.order_id,
           o.customer_id,
           o.order_status,
           o.order_purchase_timestamp,
           strftime('%Y-%m', o.order_purchase_timestamp) AS purchase_month,
           o.order_delivered_customer_date,
           o.order_estimated_delivery_date,
           CASE WHEN o.order_status IN ('canceled', 'unavailable') THEN 1 ELSE 0 END AS is_canceled,
           -- 날짜 오류 플래그. 비교 대상 날짜가 NULL이면 비교 결과도 NULL → ELSE 0 (오류 아님)
           CASE WHEN o.order_delivered_customer_date < o.order_delivered_carrier_date
                  OR o.order_delivered_carrier_date  < o.order_purchase_timestamp
                THEN 1 ELSE 0 END AS has_date_error
    FROM orders o
    WHERE strftime('%Y-%m', o.order_purchase_timestamp) BETWEEN '2017-01' AND '2018-08'
),
flagged AS (
    SELECT b.*,
           CASE WHEN b.order_status = 'delivered'
                 AND b.order_delivered_customer_date IS NOT NULL
                 AND b.has_date_error = 0
                THEN 1 ELSE 0 END AS delay_eligible
    FROM base b
)
SELECT f.order_id,
       f.customer_id,
       f.order_status,
       f.order_purchase_timestamp,
       f.purchase_month,
       f.is_canceled,
       f.has_date_error,
       f.delay_eligible,
       CASE WHEN f.delay_eligible = 1
            THEN CAST(julianday(date(f.order_delivered_customer_date))
                    - julianday(date(f.order_estimated_delivery_date)) AS INTEGER)
       END AS delay_days,
       CASE WHEN f.delay_eligible = 1
            THEN CASE WHEN date(f.order_delivered_customer_date) > date(f.order_estimated_delivery_date)
                      THEN 1 ELSE 0 END
       END AS is_late,
       r.review_score,
       CASE WHEN r.review_score IS NULL THEN NULL
            WHEN r.review_score <= 2    THEN 1 ELSE 0 END AS is_low_score,
       CASE WHEN r.review_score IS NULL THEN NULL
            WHEN r.review_score = 1     THEN 1 ELSE 0 END AS is_one_star,
       COALESCE(s.n_sellers, 0) AS n_sellers
FROM flagged f
LEFT JOIN sellers_per_order  s ON s.order_id = f.order_id   -- 품목 없는 주문도 남기려고 LEFT JOIN
LEFT JOIN v_review_per_order r ON r.order_id = f.order_id;  -- 리뷰 없는 주문도 남기려고 LEFT JOIN


-- [V3] 셀러-주문 (셀러 지표 계산용)
-- 결정 6: 셀러가 1명인 주문만 셀러에게 붙인다.
--   셀러가 여러 명인 주문은 지연/저평점이 누구 책임인지 알 수 없으므로 제외.
--   (플랫폼 전체 지표는 v_orders_clean 을 쓰므로 거기에는 포함된다)
-- HAVING COUNT(DISTINCT seller_id) = 1 로 셀러 1명 주문만 남기면,
--   MIN(seller_id)는 '그 유일한 셀러'가 된다. (GROUP BY 결과에서 셀러를 꺼내는 방법)
-- 품목 없는 주문은 order_items에 없으므로 자연히 빠진다.
DROP VIEW IF EXISTS v_seller_orders;
CREATE VIEW v_seller_orders AS
WITH single_seller_orders AS (
    SELECT order_id,
           MIN(seller_id) AS seller_id,
           COUNT(*)       AS n_items,
           SUM(price)     AS order_price
    FROM order_items
    GROUP BY order_id
    HAVING COUNT(DISTINCT seller_id) = 1
)
SELECT ss.seller_id,
       s.seller_state,
       o.order_id,
       o.purchase_month,
       o.order_status,
       o.is_canceled,
       o.delay_eligible,
       o.delay_days,
       o.is_late,
       o.review_score,
       o.is_low_score,
       o.is_one_star,
       ss.n_items,
       ss.order_price
FROM single_seller_orders ss
JOIN v_orders_clean o ON o.order_id  = ss.order_id   -- 분석 기간 밖 주문은 여기서 빠진다
JOIN sellers        s ON s.seller_id = ss.seller_id;


-- [V4] 품목 + 영문 카테고리 (카테고리 분석용)
-- 결정 9: 카테고리가 NULL이면 'unknown',
--         번역이 없는 2개는 직접 번역, 나머지는 번역 테이블 값.
-- 주문 결과 플래그(is_late 등)는 주문 단위 값을 품목마다 복사해 붙인다.
--   → 카테고리 집계 때 '주문 수'를 세려면 COUNT(DISTINCT order_id) 를 써야 한다.
DROP VIEW IF EXISTS v_items_clean;
CREATE VIEW v_items_clean AS
SELECT i.order_id,
       i.order_item_id,
       i.product_id,
       i.seller_id,
       s.seller_state,
       i.price,
       i.freight_value,
       CASE WHEN p.product_category_name IS NULL THEN 'unknown'
            WHEN t.product_category_name_english IS NOT NULL THEN t.product_category_name_english
            WHEN p.product_category_name = 'pc_gamer' THEN 'pc_gamer'
            WHEN p.product_category_name = 'portateis_cozinha_e_preparadores_de_alimentos'
                 THEN 'portable_kitchen_food_preparers'
            ELSE p.product_category_name
       END AS category,
       o.purchase_month,
       o.order_status,
       o.is_canceled,
       o.delay_eligible,
       o.is_late,
       o.is_low_score,
       o.n_sellers
FROM order_items i
JOIN v_orders_clean o ON o.order_id = i.order_id
JOIN products       p ON p.product_id = i.product_id
JOIN sellers        s ON s.seller_id = i.seller_id
LEFT JOIN category_translation t ON t.product_category_name = p.product_category_name;


-- =====================================================================
-- [CV] 뷰 검증: 행 수가 원본에서 따로 계산한 기대값과 같은가?
-- ---------------------------------------------------------------------
-- 기대값(expected)은 뷰를 쓰지 않고 원본 테이블에서 직접 센다.
-- 같은 숫자를 두 가지 길로 구해서 맞으면, JOIN에서 행이 불어나거나(중복)
-- 빠지지 않았다는 증거가 된다.
-- =====================================================================


-- [CV1] 행 수 대조
-- @output: cv1_view_row_checks
WITH checks AS (
    SELECT 'v_review_per_order' AS view_name,
           'rows = distinct reviewed orders (raw)' AS check_name,
           (SELECT COUNT(*) FROM v_review_per_order) AS actual,
           (SELECT COUNT(DISTINCT order_id) FROM order_reviews) AS expected
    UNION ALL
    SELECT 'v_orders_clean',
           'rows = raw orders purchased 2017-01 ~ 2018-08',
           (SELECT COUNT(*) FROM v_orders_clean),
           (SELECT COUNT(*) FROM orders
            WHERE strftime('%Y-%m', order_purchase_timestamp) BETWEEN '2017-01' AND '2018-08')
    UNION ALL
    SELECT 'v_orders_clean',
           'distinct order_id = rows (no duplication)',
           (SELECT COUNT(DISTINCT order_id) FROM v_orders_clean),
           (SELECT COUNT(*) FROM v_orders_clean)
    UNION ALL
    SELECT 'v_orders_clean',
           'canceled = raw canceled + unavailable in period',
           (SELECT SUM(is_canceled) FROM v_orders_clean),
           (SELECT COUNT(*) FROM orders
            WHERE order_status IN ('canceled', 'unavailable')
              AND strftime('%Y-%m', order_purchase_timestamp) BETWEEN '2017-01' AND '2018-08')
    UNION ALL
    SELECT 'v_orders_clean',
           'reviewed orders = raw reviewed orders in period',
           (SELECT COUNT(review_score) FROM v_orders_clean),
           (SELECT COUNT(DISTINCT r.order_id)
            FROM order_reviews r
            JOIN orders o ON o.order_id = r.order_id
            WHERE strftime('%Y-%m', o.order_purchase_timestamp) BETWEEN '2017-01' AND '2018-08')
    UNION ALL
    SELECT 'v_seller_orders',
           'rows = raw single-seller orders in period',
           (SELECT COUNT(*) FROM v_seller_orders),
           (SELECT COUNT(*)
            FROM (SELECT order_id FROM order_items
                  GROUP BY order_id
                  HAVING COUNT(DISTINCT seller_id) = 1) x
            JOIN orders o ON o.order_id = x.order_id
            WHERE strftime('%Y-%m', o.order_purchase_timestamp) BETWEEN '2017-01' AND '2018-08')
    UNION ALL
    SELECT 'v_seller_orders',
           'distinct order_id = rows (one seller per order)',
           (SELECT COUNT(DISTINCT order_id) FROM v_seller_orders),
           (SELECT COUNT(*) FROM v_seller_orders)
    UNION ALL
    SELECT 'v_items_clean',
           'rows = raw order_items of orders in period',
           (SELECT COUNT(*) FROM v_items_clean),
           (SELECT COUNT(*)
            FROM order_items i
            JOIN orders o ON o.order_id = i.order_id
            WHERE strftime('%Y-%m', o.order_purchase_timestamp) BETWEEN '2017-01' AND '2018-08')
    UNION ALL
    SELECT 'v_items_clean',
           'distinct (order_id, order_item_id) = rows',
           (SELECT COUNT(DISTINCT order_id || '-' || order_item_id) FROM v_items_clean),
           (SELECT COUNT(*) FROM v_items_clean)
    UNION ALL
    SELECT 'v_items_clean',
           'unknown category = raw NULL-category items in period',
           (SELECT SUM(CASE WHEN category = 'unknown' THEN 1 ELSE 0 END) FROM v_items_clean),
           (SELECT COUNT(*)
            FROM order_items i
            JOIN orders   o ON o.order_id   = i.order_id
            JOIN products p ON p.product_id = i.product_id
            WHERE p.product_category_name IS NULL
              AND strftime('%Y-%m', o.order_purchase_timestamp) BETWEEN '2017-01' AND '2018-08')
)
SELECT view_name,
       check_name,
       actual,
       expected,
       CASE WHEN actual = expected THEN 'OK' ELSE 'CHECK' END AS status
FROM checks;


-- [CV2] v_orders_clean 구성: 주문이 어디로 나뉘는지
-- 왜: 셀러 지표(v_seller_orders)에서 빠지는 주문이 몇 건인지,
--     지연 판정에서 빠지는 주문이 몇 건인지 한눈에 본다.
--     n_single_seller + n_multi_seller + n_no_items = n_orders 이어야 한다.
-- @output: cv2_orders_clean_breakdown
SELECT COUNT(*)                                            AS n_orders,
       SUM(CASE WHEN n_sellers = 1 THEN 1 ELSE 0 END)      AS n_single_seller,
       SUM(CASE WHEN n_sellers > 1 THEN 1 ELSE 0 END)      AS n_multi_seller,
       SUM(CASE WHEN n_sellers = 0 THEN 1 ELSE 0 END)      AS n_no_items,
       SUM(is_canceled)                                    AS n_canceled,
       SUM(delay_eligible)                                 AS n_delay_eligible,
       SUM(CASE WHEN order_status = 'delivered' AND delay_eligible = 0 THEN 1 ELSE 0 END)
                                                           AS n_delivered_not_eligible,
       SUM(is_late)                                        AS n_late,
       ROUND(100.0 * AVG(is_late), 2)                      AS late_rate_pct,
       COUNT(review_score)                                 AS n_reviewed,
       SUM(is_low_score)                                   AS n_low_score,
       ROUND(100.0 * AVG(is_low_score), 2)                 AS low_score_rate_pct
FROM v_orders_clean;


-- [CV3] 지연 판정 대상이 아닌 delivered 주문의 이유
-- 왜: CV2의 n_delivered_not_eligible 이 결정 3의 두 가지 이유(수령일 없음, 날짜 오류)로
--     모두 설명되는지 확인한다.
-- @output: cv3_delivered_not_eligible_reasons
SELECT CASE WHEN o.order_delivered_customer_date IS NULL THEN 'no customer delivery date'
            WHEN c.has_date_error = 1                    THEN 'clear date-order error'
            ELSE 'other (unexpected)' END AS reason,
       COUNT(*) AS n_orders
FROM v_orders_clean c
JOIN orders o ON o.order_id = c.order_id
WHERE c.order_status = 'delivered'
  AND c.delay_eligible = 0
GROUP BY reason;
