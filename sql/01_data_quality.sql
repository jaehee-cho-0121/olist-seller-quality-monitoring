-- =====================================================================
-- 01_data_quality.sql : 분석 전에 데이터를 믿을 수 있는지 점검
-- ---------------------------------------------------------------------
-- 목적: 뒤 단계(지연률, 저평점 비율, 위험 셀러 판정)의 숫자가
--       데이터 문제 때문에 왜곡되지 않도록, 문제를 먼저 찾아 건수로 기록한다.
-- 처리 결정은 02_clean_views.sql 에서 뷰로 반영한다.
-- =====================================================================


-- [DQ1] 테이블별 행 수 vs 키 고유값 수
-- 왜: 행 수와 고유 키 수가 다르면 "키가 중복된다"는 뜻이다.
--     JOIN할 때 중복 키가 있으면 행이 불어나서 집계가 부풀려진다.
-- 복합키(주문+품목순번 등)는 문자열로 이어 붙여 하나의 키로 센다.
-- @output: dq1_row_vs_key_counts
SELECT 'orders' AS table_name, 'order_id' AS key_def,
       COUNT(*) AS n_rows, COUNT(DISTINCT order_id) AS n_distinct_keys
FROM orders
UNION ALL
SELECT 'customers', 'customer_id', COUNT(*), COUNT(DISTINCT customer_id) FROM customers
UNION ALL
SELECT 'sellers', 'seller_id', COUNT(*), COUNT(DISTINCT seller_id) FROM sellers
UNION ALL
SELECT 'products', 'product_id', COUNT(*), COUNT(DISTINCT product_id) FROM products
UNION ALL
SELECT 'order_items', 'order_id + order_item_id',
       COUNT(*), COUNT(DISTINCT order_id || '-' || order_item_id) FROM order_items
UNION ALL
SELECT 'order_payments', 'order_id + payment_sequential',
       COUNT(*), COUNT(DISTINCT order_id || '-' || payment_sequential) FROM order_payments
UNION ALL
SELECT 'order_reviews', 'review_id', COUNT(*), COUNT(DISTINCT review_id) FROM order_reviews
UNION ALL
SELECT 'order_reviews', 'review_id + order_id',
       COUNT(*), COUNT(DISTINCT review_id || '-' || order_id) FROM order_reviews
UNION ALL
SELECT 'geolocation', 'zip_code_prefix',
       COUNT(*), COUNT(DISTINCT geolocation_zip_code_prefix) FROM geolocation
UNION ALL
SELECT 'category_translation', 'product_category_name',
       COUNT(*), COUNT(DISTINCT product_category_name) FROM category_translation;


-- [DQ2] 주문 상태별 날짜 컬럼 결측
-- 왜: 결측이 "정상"인지 "이상"인지는 주문 상태에 따라 다르다.
--     예) 취소 주문에 고객 수령일이 없는 건 정상,
--         delivered(배송완료)인데 수령일이 없으면 이상 → 지연 계산에서 빼야 한다.
-- SUM(CASE WHEN ... THEN 1 ELSE 0 END) 는 조건을 만족하는 행 수를 세는 패턴이다.
-- @output: dq2_order_date_nulls_by_status
SELECT order_status,
       COUNT(*) AS n_orders,
       SUM(CASE WHEN order_approved_at             IS NULL THEN 1 ELSE 0 END) AS null_approved,
       SUM(CASE WHEN order_delivered_carrier_date  IS NULL THEN 1 ELSE 0 END) AS null_carrier,
       SUM(CASE WHEN order_delivered_customer_date IS NULL THEN 1 ELSE 0 END) AS null_delivered_customer,
       SUM(CASE WHEN order_estimated_delivery_date IS NULL THEN 1 ELSE 0 END) AS null_estimated
FROM orders
GROUP BY order_status
ORDER BY n_orders DESC;


-- [DQ3] 주문당 리뷰 개수 분포
-- 왜: 리뷰 점수는 주문 단위로 붙여서 분석할 예정이다.
--     한 주문에 리뷰가 2개 이상이면 그대로 JOIN 시 주문이 2번 집계되고,
--     리뷰가 0개인 주문은 저평점 비율의 분모에서 어떻게 다룰지 정해야 한다.
-- LEFT JOIN: 리뷰가 없는 주문도 남기기 위해 (INNER JOIN이면 사라진다)
-- @output: dq3_reviews_per_order
WITH review_cnt AS (
    SELECT o.order_id,
           COUNT(r.review_id) AS n_reviews   -- r이 NULL이면 0으로 세어진다
    FROM orders o
    LEFT JOIN order_reviews r ON r.order_id = o.order_id
    GROUP BY o.order_id
)
SELECT n_reviews,
       COUNT(*) AS n_orders
FROM review_cnt
GROUP BY n_reviews
ORDER BY n_reviews;


-- [DQ4] 리뷰가 여러 개인 주문: 점수가 서로 다른가?
-- 왜: 여러 리뷰의 점수가 모두 같다면 어느 것을 골라도 결과가 같지만,
--     다르면 "어떤 리뷰를 대표로 쓸지" 규칙이 결과에 영향을 준다.
-- @output: dq4_multi_review_score_conflict
WITH multi AS (
    SELECT order_id,
           COUNT(*)                     AS n_reviews,
           COUNT(DISTINCT review_score) AS n_distinct_scores
    FROM order_reviews
    GROUP BY order_id
    HAVING COUNT(*) > 1
)
SELECT CASE WHEN n_distinct_scores = 1 THEN 'same score' ELSE 'different scores' END AS score_pattern,
       COUNT(*) AS n_orders
FROM multi
GROUP BY score_pattern;


-- [DQ5] 하나의 review_id가 여러 주문에 연결된 경우
-- 왜: review_id가 고유하지 않으면 리뷰 테이블의 진짜 단위가 무엇인지 확인해야 한다.
--     (DQ1에서 review_id 고유값 < 행 수 로 나오는 원인 확인)
-- @output: dq5_review_id_shared
WITH per_review AS (
    SELECT review_id, COUNT(DISTINCT order_id) AS n_orders
    FROM order_reviews
    GROUP BY review_id
)
SELECT n_orders AS orders_per_review_id,
       COUNT(*) AS n_review_ids
FROM per_review
GROUP BY n_orders
ORDER BY n_orders;


-- [DQ6] 날짜 순서 이상치
-- 왜: 정상 흐름은 구매 → 승인 → 택배 인계 → 고객 수령 이다.
--     순서가 뒤집힌 행은 기록 오류일 가능성이 높고, 지연일수 계산을 왜곡한다.
-- 날짜가 'YYYY-MM-DD HH:MM:SS' 형식이라 문자열 비교(<)로 시간 순서를 비교할 수 있다.
-- NULL과의 비교는 NULL(=거짓 취급)이 되므로, 두 날짜가 다 있는 행만 자연스럽게 세어진다.
-- @output: dq6_date_order_anomalies
SELECT 'approved before purchase' AS check_name,
       SUM(CASE WHEN order_approved_at < order_purchase_timestamp THEN 1 ELSE 0 END) AS n_rows
FROM orders
UNION ALL
SELECT 'carrier handoff before purchase',
       SUM(CASE WHEN order_delivered_carrier_date < order_purchase_timestamp THEN 1 ELSE 0 END)
FROM orders
UNION ALL
SELECT 'carrier handoff before approval',
       SUM(CASE WHEN order_delivered_carrier_date < order_approved_at THEN 1 ELSE 0 END)
FROM orders
UNION ALL
SELECT 'customer delivery before carrier handoff',
       SUM(CASE WHEN order_delivered_customer_date < order_delivered_carrier_date THEN 1 ELSE 0 END)
FROM orders
UNION ALL
SELECT 'customer delivery before purchase',
       SUM(CASE WHEN order_delivered_customer_date < order_purchase_timestamp THEN 1 ELSE 0 END)
FROM orders
UNION ALL
SELECT 'estimated delivery before purchase',
       SUM(CASE WHEN order_estimated_delivery_date < date(order_purchase_timestamp) THEN 1 ELSE 0 END)
FROM orders
UNION ALL
SELECT 'status=delivered but no customer delivery date',
       SUM(CASE WHEN order_status = 'delivered' AND order_delivered_customer_date IS NULL THEN 1 ELSE 0 END)
FROM orders
UNION ALL
SELECT 'status<>delivered but has customer delivery date',
       SUM(CASE WHEN order_status <> 'delivered' AND order_delivered_customer_date IS NOT NULL THEN 1 ELSE 0 END)
FROM orders;


-- [DQ7] 월별 주문 수와 상태
-- 왜: 데이터 기간의 시작/끝에 주문이 거의 없는 달이 있으면,
--     그 달의 비율 지표(지연률 등)는 표본이 작아 크게 흔들린다.
--     → 분석 기간을 어디부터 어디까지로 할지 정하는 근거.
-- strftime('%Y-%m', ...) : 타임스탬프에서 '연-월'만 잘라낸다.
-- @output: dq7_monthly_order_counts
SELECT strftime('%Y-%m', order_purchase_timestamp) AS purchase_month,
       COUNT(*) AS n_orders,
       SUM(CASE WHEN order_status = 'delivered' THEN 1 ELSE 0 END) AS n_delivered,
       SUM(CASE WHEN order_status IN ('canceled', 'unavailable') THEN 1 ELSE 0 END) AS n_canceled_or_unavail,
       SUM(CASE WHEN order_status NOT IN ('delivered', 'canceled', 'unavailable') THEN 1 ELSE 0 END) AS n_other_status
FROM orders
GROUP BY purchase_month
ORDER BY purchase_month;


-- [DQ8] 참조 무결성: 연결이 끊긴 레코드
-- 왜: 품목의 상품/셀러가 마스터 테이블에 없으면 카테고리·지역 분석에서 빠진다.
--     주문에 품목이 하나도 없으면 셀러를 알 수 없어 셀러 지표에서 빠진다.
-- NOT EXISTS: "짝이 되는 행이 없는" 행을 찾는 표준 패턴.
-- @output: dq8_orphan_records
SELECT 'order_items with no matching order' AS check_name, COUNT(*) AS n_rows
FROM order_items i
WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = i.order_id)
UNION ALL
SELECT 'order_items with no matching product', COUNT(*)
FROM order_items i
WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.product_id = i.product_id)
UNION ALL
SELECT 'order_items with no matching seller', COUNT(*)
FROM order_items i
WHERE NOT EXISTS (SELECT 1 FROM sellers s WHERE s.seller_id = i.seller_id)
UNION ALL
SELECT 'orders with no items', COUNT(*)
FROM orders o
WHERE NOT EXISTS (SELECT 1 FROM order_items i WHERE i.order_id = o.order_id)
UNION ALL
SELECT 'reviews with no matching order', COUNT(*)
FROM order_reviews r
WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = r.order_id)
UNION ALL
SELECT 'orders with no matching customer', COUNT(*)
FROM orders o
WHERE NOT EXISTS (SELECT 1 FROM customers c WHERE c.customer_id = o.customer_id);


-- [DQ9] 카테고리 결측 / 영문 번역 누락
-- 왜: 카테고리별 집중도 분석에서 카테고리가 비어 있거나 번역이 없으면
--     'unknown'으로 묶을지, 포르투갈어 원문을 쓸지 정해야 한다.
-- @output: dq9_category_gaps
SELECT 'products with NULL category' AS check_name, COUNT(*) AS n_rows
FROM products
WHERE product_category_name IS NULL
UNION ALL
SELECT 'products whose category has no English translation', COUNT(*)
FROM products p
LEFT JOIN category_translation t ON t.product_category_name = p.product_category_name
WHERE p.product_category_name IS NOT NULL
  AND t.product_category_name IS NULL
UNION ALL
SELECT 'distinct untranslated category names', COUNT(DISTINCT p.product_category_name)
FROM products p
LEFT JOIN category_translation t ON t.product_category_name = p.product_category_name
WHERE p.product_category_name IS NOT NULL
  AND t.product_category_name IS NULL;


-- [DQ9b] 번역이 없는 카테고리명 목록
-- 왜: 몇 개 안 되면 직접 확인해서 처리 방법(원문 유지 등)을 정할 수 있다.
-- @output: dq9b_untranslated_categories
SELECT p.product_category_name, COUNT(*) AS n_products
FROM products p
LEFT JOIN category_translation t ON t.product_category_name = p.product_category_name
WHERE p.product_category_name IS NOT NULL
  AND t.product_category_name IS NULL
GROUP BY p.product_category_name;


-- [DQ10] 값 범위 이상치
-- 왜: 가격 0 이하, 리뷰 점수 1~5 범위 밖 같은 값은 입력 오류일 수 있다.
-- @output: dq10_value_range_checks
SELECT 'price <= 0' AS check_name, COUNT(*) AS n_rows FROM order_items WHERE price <= 0
UNION ALL
SELECT 'freight_value < 0', COUNT(*) FROM order_items WHERE freight_value < 0
UNION ALL
SELECT 'review_score NULL or outside 1-5', COUNT(*)
FROM order_reviews WHERE review_score IS NULL OR review_score NOT BETWEEN 1 AND 5
UNION ALL
SELECT 'payment_value <= 0', COUNT(*) FROM order_payments WHERE payment_value <= 0
UNION ALL
SELECT 'payment_type = not_defined', COUNT(*) FROM order_payments WHERE payment_type = 'not_defined';


-- [DQ11] 한 주문에 셀러가 여러 명인 경우
-- 왜: 배송 지연과 리뷰는 "주문" 단위로 기록되는데, 셀러 지표는 "셀러" 단위로 만든다.
--     셀러가 2명 이상인 주문의 지연/저평점을 누구 책임으로 볼지 정해야 한다.
--     이런 주문이 적으면 단순하게 처리해도 영향이 작다.
-- @output: dq11_sellers_per_order
WITH per_order AS (
    SELECT order_id, COUNT(DISTINCT seller_id) AS n_sellers
    FROM order_items
    GROUP BY order_id
)
SELECT n_sellers AS sellers_in_order,
       COUNT(*) AS n_orders,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS pct_of_orders
       -- SUM(COUNT(*)) OVER () : 그룹별 건수를 전체 합으로 나눠 비율을 구하는 윈도우 함수
FROM per_order
GROUP BY n_sellers
ORDER BY n_sellers;


-- [DQ12] geolocation 우편번호 중복
-- 왜: 우편번호 하나에 좌표가 여러 개 있으면 JOIN 시 행이 폭증한다.
--     이번 분석은 지역을 seller_state(주)로 보므로 geolocation은 쓰지 않지만,
--     안 쓰는 이유를 숫자로 남겨 둔다.
-- @output: dq12_geolocation_dupes
WITH per_zip AS (
    SELECT geolocation_zip_code_prefix, COUNT(*) AS n_rows
    FROM geolocation
    GROUP BY geolocation_zip_code_prefix
)
SELECT COUNT(*)              AS n_zip_prefixes,
       SUM(n_rows)           AS n_rows,
       SUM(CASE WHEN n_rows > 1 THEN 1 ELSE 0 END) AS n_zip_with_multiple_rows,
       MAX(n_rows)           AS max_rows_per_zip
FROM per_zip;


-- [DQ13] 날짜 문자열 형식 점검
-- 왜: 위의 DQ6처럼 날짜를 '문자열 비교(<)'로 비교하려면
--     모든 값이 'YYYY-MM-DD HH:MM:SS'(19자) 형식이어야 한다.
--     형식이 섞여 있으면 문자열 순서와 시간 순서가 어긋난다.
-- COUNT(컬럼)은 NULL을 빼고 센다. 결측은 DQ2에서 이미 봤으므로 여기선 값이 있는 행만 본다.
-- @output: dq13_timestamp_format
SELECT 'orders.order_purchase_timestamp' AS column_name,
       COUNT(order_purchase_timestamp) AS n_non_null,
       SUM(CASE WHEN length(order_purchase_timestamp) <> 19 THEN 1 ELSE 0 END) AS n_bad_format
FROM orders
UNION ALL
SELECT 'orders.order_approved_at', COUNT(order_approved_at),
       SUM(CASE WHEN length(order_approved_at) <> 19 THEN 1 ELSE 0 END) FROM orders
UNION ALL
SELECT 'orders.order_delivered_carrier_date', COUNT(order_delivered_carrier_date),
       SUM(CASE WHEN length(order_delivered_carrier_date) <> 19 THEN 1 ELSE 0 END) FROM orders
UNION ALL
SELECT 'orders.order_delivered_customer_date', COUNT(order_delivered_customer_date),
       SUM(CASE WHEN length(order_delivered_customer_date) <> 19 THEN 1 ELSE 0 END) FROM orders
UNION ALL
SELECT 'orders.order_estimated_delivery_date', COUNT(order_estimated_delivery_date),
       SUM(CASE WHEN length(order_estimated_delivery_date) <> 19 THEN 1 ELSE 0 END) FROM orders
UNION ALL
SELECT 'order_reviews.review_creation_date', COUNT(review_creation_date),
       SUM(CASE WHEN length(review_creation_date) <> 19 THEN 1 ELSE 0 END) FROM order_reviews
UNION ALL
SELECT 'order_reviews.review_answer_timestamp', COUNT(review_answer_timestamp),
       SUM(CASE WHEN length(review_answer_timestamp) <> 19 THEN 1 ELSE 0 END) FROM order_reviews;


-- [DQ14] 품목이 없는 주문의 상태
-- 왜: DQ8에서 '품목 없는 주문'이 나왔다. 품목이 없으면 셀러를 알 수 없으므로
--     어떤 상태의 주문이 셀러 지표에서 빠지게 되는지 확인한다. (특히 취소율에 영향)
-- @output: dq14_orders_without_items_by_status
SELECT o.order_status,
       COUNT(*) AS n_orders_total,
       SUM(CASE WHEN NOT EXISTS (SELECT 1 FROM order_items i WHERE i.order_id = o.order_id)
                THEN 1 ELSE 0 END) AS n_orders_without_items
FROM orders o
GROUP BY o.order_status
ORDER BY n_orders_without_items DESC, n_orders_total DESC;


-- [DQ15] 리뷰 날짜 이상치
-- 왜: 리뷰는 보통 배송 후에 요청(creation)되고, 그 뒤에 응답(answer)된다.
--     순서가 어긋난 리뷰가 많으면 "리뷰가 배송 경험을 반영한다"는 가정이 약해진다.
-- date(...) : 시각을 떼고 날짜만 남긴다. (review_creation_date는 항상 00:00:00)
-- @output: dq15_review_date_anomalies
SELECT 'answer before creation' AS check_name,
       SUM(CASE WHEN r.review_answer_timestamp < r.review_creation_date THEN 1 ELSE 0 END) AS n_rows
FROM order_reviews r
UNION ALL
SELECT 'review created before purchase date',
       SUM(CASE WHEN date(r.review_creation_date) < date(o.order_purchase_timestamp) THEN 1 ELSE 0 END)
FROM order_reviews r
JOIN orders o ON o.order_id = r.order_id
UNION ALL
SELECT 'review created before customer delivery date (delivered orders)',
       SUM(CASE WHEN date(r.review_creation_date) < date(o.order_delivered_customer_date) THEN 1 ELSE 0 END)
FROM order_reviews r
JOIN orders o ON o.order_id = r.order_id
WHERE o.order_status = 'delivered';


-- [DQ16] 데이터의 끝: 마지막 날짜들
-- 왜: 데이터가 끝나는 시점 근처의 주문은 아직 배송 중일 수 있다.
--     늦게 도착할 주문이 '아직 도착 안 함'으로 빠지면 마지막 달들의 지연률이
--     실제보다 낮게 보인다(관측 중단 편향). 분석 기간의 끝을 정하는 근거.
-- @output: dq16_data_end_dates
SELECT MIN(order_purchase_timestamp)      AS first_purchase,
       MAX(order_purchase_timestamp)      AS last_purchase,
       MAX(order_delivered_customer_date) AS last_customer_delivery,
       MAX(order_estimated_delivery_date) AS last_estimated_delivery,
       (SELECT MAX(review_answer_timestamp) FROM order_reviews) AS last_review_answer
FROM orders;


-- =====================================================================
-- [DI] 처리 결정용 영향 건수
-- ---------------------------------------------------------------------
-- 위 점검에서 나온 문제마다 처리 방법 후보를 놓고,
-- "어떤 방법을 고르면 숫자가 얼마나 달라지는지"를 미리 센다.
-- 결정된 내용은 02_clean_views.sql 에 반영한다.
-- =====================================================================


-- [DI1] 리뷰가 여러 개인 주문: 대표 점수를 무엇으로 할까?
-- 후보 A: 가장 늦게 응답한 리뷰 (고객의 최종 의견)
-- 후보 B: 리뷰 점수 평균
-- 후보 C: 가장 낮은 점수 (보수적: 불만을 놓치지 않음)
-- 리뷰가 있는 전체 주문에서 '저평점(1~2점) 주문 수'와 '1점 주문 수'를 후보별로 비교한다.
-- ROW_NUMBER() OVER (PARTITION BY order_id ORDER BY ... DESC):
--   주문마다 리뷰에 1,2,3.. 순번을 매긴다. 가장 늦게 응답한 리뷰가 1번.
--   응답 시각이 같으면 review_id 순으로 정해서 실행할 때마다 결과가 같게 한다.
-- @output: di1_multi_review_options
WITH ranked AS (
    SELECT order_id,
           review_score,
           ROW_NUMBER() OVER (PARTITION BY order_id
                              ORDER BY review_answer_timestamp DESC, review_id) AS rn
    FROM order_reviews
),
per_order AS (
    SELECT order_id,
           COUNT(*)                                    AS n_reviews,
           MAX(CASE WHEN rn = 1 THEN review_score END) AS score_latest,
           AVG(review_score)                           AS score_avg,
           MIN(review_score)                           AS score_min
    FROM ranked
    GROUP BY order_id
)
SELECT 'A: latest answer' AS option,
       COUNT(*) AS n_reviewed_orders,
       SUM(CASE WHEN score_latest <= 2 THEN 1 ELSE 0 END) AS n_low_score_orders,
       SUM(CASE WHEN score_latest = 1  THEN 1 ELSE 0 END) AS n_one_star_orders,
       SUM(CASE WHEN n_reviews > 1 AND score_latest <= 2 THEN 1 ELSE 0 END) AS n_low_among_multi_review
FROM per_order
UNION ALL
SELECT 'B: average score', COUNT(*),
       SUM(CASE WHEN score_avg <= 2 THEN 1 ELSE 0 END),
       SUM(CASE WHEN score_avg = 1  THEN 1 ELSE 0 END),
       SUM(CASE WHEN n_reviews > 1 AND score_avg <= 2 THEN 1 ELSE 0 END)
FROM per_order
UNION ALL
SELECT 'C: minimum score', COUNT(*),
       SUM(CASE WHEN score_min <= 2 THEN 1 ELSE 0 END),
       SUM(CASE WHEN score_min = 1  THEN 1 ELSE 0 END),
       SUM(CASE WHEN n_reviews > 1 AND score_min <= 2 THEN 1 ELSE 0 END)
FROM per_order;


-- [DI2] 리뷰가 없는 주문은 어떤 상태인가?
-- 왜: 리뷰 없는 주문을 저평점 비율의 분모에 넣으면 비율이 희석된다.
--     어떤 상태의 주문이 리뷰가 없는지 보고 분모 규칙을 정한다.
-- @output: di2_unreviewed_orders_by_status
SELECT o.order_status,
       COUNT(*) AS n_orders_without_review
FROM orders o
WHERE NOT EXISTS (SELECT 1 FROM order_reviews r WHERE r.order_id = o.order_id)
GROUP BY o.order_status
ORDER BY n_orders_without_review DESC;


-- [DI3] 지연 계산에 넣을 배송완료 주문의 범위
-- 지연 판정(임시): 고객 수령일(날짜) > 예상 도착일(날짜) 이면 지연. (DI4 참고)
-- 후보 A: delivered 이면서 고객 수령일이 있는 주문 전부
-- 후보 B: A에서 날짜 순서가 명백히 틀린 행 제외
--         (고객 수령 < 택배 인계, 또는 택배 인계 < 구매)
-- 후보 C: B에서 '택배 인계 < 결제 승인' 행까지 제외
-- 후보마다 남는 주문 수, 지연 주문 수, 지연률을 비교한다.
-- @output: di3_delivery_scope_options
WITH base AS (
    SELECT CASE WHEN date(order_delivered_customer_date) > date(order_estimated_delivery_date)
                THEN 1 ELSE 0 END AS is_late,
           CASE WHEN order_delivered_customer_date < order_delivered_carrier_date
                  OR order_delivered_carrier_date < order_purchase_timestamp
                THEN 1 ELSE 0 END AS clear_date_error,
           CASE WHEN order_delivered_carrier_date < order_approved_at
                THEN 1 ELSE 0 END AS carrier_before_approval
    FROM orders
    WHERE order_status = 'delivered'
      AND order_delivered_customer_date IS NOT NULL
)
SELECT 'A: all delivered with date' AS option,
       COUNT(*) AS n_orders,
       SUM(is_late) AS n_late,
       ROUND(100.0 * SUM(is_late) / COUNT(*), 2) AS late_rate_pct
FROM base
UNION ALL
SELECT 'B: A minus clear date errors',
       COUNT(*), SUM(is_late), ROUND(100.0 * SUM(is_late) / COUNT(*), 2)
FROM base
WHERE clear_date_error = 0
UNION ALL
SELECT 'C: B minus carrier-before-approval',
       COUNT(*), SUM(is_late), ROUND(100.0 * SUM(is_late) / COUNT(*), 2)
FROM base
WHERE clear_date_error = 0 AND carrier_before_approval = 0;


-- [DI4] 지연을 '날짜'로 볼까, '시각'으로 볼까?
-- 왜: 예상 도착일은 시각이 00:00:00 으로만 기록돼 있다.
--     시각으로 비교하면 '예상일 당일 오후 도착'도 지연이 되어 버린다.
--     고객이 안내받는 것은 날짜이므로 날짜 비교가 자연스럽지만, 차이를 숫자로 확인한다.
-- @output: di4_late_definition_options
SELECT COUNT(*) AS n_delivered_orders,
       SUM(CASE WHEN date(order_delivered_customer_date) > date(order_estimated_delivery_date)
                THEN 1 ELSE 0 END) AS n_late_by_date,
       SUM(CASE WHEN order_delivered_customer_date > order_estimated_delivery_date
                THEN 1 ELSE 0 END) AS n_late_by_timestamp,
       SUM(CASE WHEN date(order_delivered_customer_date) = date(order_estimated_delivery_date)
                THEN 1 ELSE 0 END) AS n_delivered_on_estimated_day
FROM orders
WHERE order_status = 'delivered'
  AND order_delivered_customer_date IS NOT NULL;


-- [DI5] 상태는 배송완료가 아닌데 고객 수령일이 있는 주문
-- 왜: DQ6에서 나온 건. 상태와 날짜 중 무엇을 믿을지 정하려면 실제 상태를 봐야 한다.
-- @output: di5_non_delivered_with_delivery_date
SELECT order_status, COUNT(*) AS n_orders
FROM orders
WHERE order_status <> 'delivered'
  AND order_delivered_customer_date IS NOT NULL
GROUP BY order_status;


-- [DI6] 셀러가 여러 명인 주문: 셀러 지표에 얼마나 영향을 주나?
-- 후보 A: 주문에 참여한 셀러 모두에게 그 주문의 결과(지연/저평점/취소)를 붙인다
-- 후보 B: 셀러가 여러 명인 주문은 셀러 지표에서 제외
-- 후보 C: 주문 금액이 가장 큰 셀러 한 명에게만 붙인다
-- 아래는 '셀러 1명 주문' vs '여러 명 주문'의 규모와 지연/저평점/취소 건수.
-- n_seller_order_pairs = 후보 A를 고를 때 셀러 지표에 들어가는 (셀러, 주문) 행 수.
-- 대표 리뷰는 DI1의 후보 A(최신 응답)로 임시 계산한다.
-- @output: di6_multi_seller_impact
WITH sellers_per_order AS (
    SELECT order_id, COUNT(DISTINCT seller_id) AS n_sellers
    FROM order_items
    GROUP BY order_id
),
latest_review AS (
    SELECT order_id, review_score,
           ROW_NUMBER() OVER (PARTITION BY order_id
                              ORDER BY review_answer_timestamp DESC, review_id) AS rn
    FROM order_reviews
)
SELECT CASE WHEN s.n_sellers = 1 THEN 'single seller' ELSE 'multiple sellers' END AS order_type,
       COUNT(*)         AS n_orders,
       SUM(s.n_sellers) AS n_seller_order_pairs,
       SUM(CASE WHEN o.order_status = 'delivered'
                 AND date(o.order_delivered_customer_date) > date(o.order_estimated_delivery_date)
                THEN 1 ELSE 0 END) AS n_late_orders,
       SUM(CASE WHEN r.review_score <= 2 THEN 1 ELSE 0 END) AS n_low_score_orders,
       SUM(CASE WHEN o.order_status IN ('canceled', 'unavailable') THEN 1 ELSE 0 END) AS n_canceled_or_unavail
FROM sellers_per_order s
JOIN orders o ON o.order_id = s.order_id
LEFT JOIN latest_review r ON r.order_id = s.order_id AND r.rn = 1
GROUP BY order_type;


-- [DI7] '취소'를 어떤 상태로 정의할까?
-- 후보 A: canceled 만
-- 후보 B: canceled + unavailable (재고 없음 등으로 판매 불가)
-- 셀러 지표에는 품목(=셀러)이 있는 주문만 붙일 수 있으므로 그 수를 같이 본다.
-- @output: di7_cancel_definition_options
SELECT o.order_status,
       COUNT(*) AS n_orders,
       SUM(CASE WHEN EXISTS (SELECT 1 FROM order_items i WHERE i.order_id = o.order_id)
                THEN 1 ELSE 0 END) AS n_attributable_to_seller,
       SUM(CASE WHEN o.order_delivered_carrier_date IS NOT NULL THEN 1 ELSE 0 END) AS n_handed_to_carrier
FROM orders o
WHERE o.order_status IN ('canceled', 'unavailable')
GROUP BY o.order_status;


-- [DI8] 분석 기간을 어디까지로 할까?
-- 후보 A: 전체 기간 (2016-09 ~ 2018-10)
-- 후보 B: 2017-01 ~ 2018-08 (앞쪽 공백기와, 주문이 거의 없는 마지막 두 달 제외)
-- 후보 C: 2017-01 ~ 2018-07 (데이터 끝 근처에서 결과가 덜 확정된 달을 더 보수적으로 제외)
-- not_final = delivered/canceled/unavailable 이 아닌, 아직 진행 중인 상태의 주문.
-- @output: di8_period_options
WITH m AS (
    SELECT strftime('%Y-%m', order_purchase_timestamp) AS ym,
           CASE WHEN order_status NOT IN ('delivered', 'canceled', 'unavailable')
                THEN 1 ELSE 0 END AS not_final
    FROM orders
)
SELECT 'A: 2016-09 ~ 2018-10' AS option, COUNT(*) AS n_orders, SUM(not_final) AS n_not_final
FROM m
UNION ALL
SELECT 'B: 2017-01 ~ 2018-08', COUNT(*), SUM(not_final)
FROM m WHERE ym BETWEEN '2017-01' AND '2018-08'
UNION ALL
SELECT 'C: 2017-01 ~ 2018-07', COUNT(*), SUM(not_final)
FROM m WHERE ym BETWEEN '2017-01' AND '2018-07';


-- [DI8b] 2018년 월별: 진행 중 주문 비율
-- 왜: 끝으로 갈수록 진행 중 비율이 커지면 그 달의 결과는 아직 덜 확정된 것이다.
-- @output: di8b_2018_not_final_by_month
SELECT strftime('%Y-%m', order_purchase_timestamp) AS purchase_month,
       COUNT(*) AS n_orders,
       SUM(CASE WHEN order_status NOT IN ('delivered', 'canceled', 'unavailable')
                THEN 1 ELSE 0 END) AS n_not_final,
       ROUND(100.0 * SUM(CASE WHEN order_status NOT IN ('delivered', 'canceled', 'unavailable')
                              THEN 1 ELSE 0 END) / COUNT(*), 2) AS not_final_pct
FROM orders
WHERE order_purchase_timestamp >= '2018-01-01'
GROUP BY purchase_month
ORDER BY purchase_month;


-- [DI9] 카테고리 결측/미번역: 판매된 품목 기준으로 얼마나 되나?
-- 왜: 상품 수(DQ9)보다 '실제로 팔린 품목 수'가 카테고리 분석에 직접 영향을 준다.
-- @output: di9_category_gap_items
SELECT CASE WHEN p.product_category_name IS NULL THEN 'NULL category'
            WHEN t.product_category_name IS NULL THEN 'no English translation'
            ELSE 'ok' END AS category_status,
       COUNT(*) AS n_order_items,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS pct_of_items
FROM order_items i
JOIN products p ON p.product_id = i.product_id
LEFT JOIN category_translation t ON t.product_category_name = p.product_category_name
GROUP BY category_status
ORDER BY n_order_items DESC;
