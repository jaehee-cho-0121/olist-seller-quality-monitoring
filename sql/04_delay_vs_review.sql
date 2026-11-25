-- =====================================================================
-- 04_delay_vs_review.sql : 3단계 - 배송 지연일수와 리뷰 점수, 그리고 지연은 어디서 생기나
-- ---------------------------------------------------------------------
-- 질문 1: 예상 도착일보다 늦을수록 리뷰 점수가 떨어지는가? 일찍 오면 점수가 오르는가?
-- 질문 2: 고객 주(배송지)별 지연률은 어떻게 다른가?
-- 질문 3: SP 셀러의 지연률이 높은 것은 셀러 탓인가, 배송 경로(다른 주로 보내는 주문) 탓인가?
--
-- 주의: 이 파일의 결과는 '같이 움직인다(상관)'는 것만 보여준다.
--       지연이 저평점의 원인이라고 단정하지 않는다. (docs/notes_ko/analysis_notes.md 3단계 한계 참고)
--
-- 입력: 02_clean_views.sql 의 정제 뷰
--   - 질문 1, 2: v_orders_clean  (플랫폼 전체. 셀러 여러 명 주문도 포함)
--   - 질문 3   : v_seller_orders (셀러 1명 주문만. 셀러 주를 알아야 하므로. 결정 6)
--   - delay_days = date(수령) - date(예상 도착)  (결정 4) : 음수 = 일찍, 0 = 당일, 양수 = 지연
--   - 지연 판정 대상(delay_eligible = 1)이 아닌 주문은 delay_days, is_late 가 NULL
--
-- 출력: s3_*.csv 는 7단계 대시보드용 (건수 n_*, 비율 *_pct 0~100 소수 둘째 자리, 집계값만)
--       dec3_*.csv 는 구간 결정용 비교표 (대시보드에서 쓰지 않음)
--
-- 실행 순서: 02_clean_views.sql 먼저 → python scripts/run_sql.py sql/04_delay_vs_review.sql
-- =====================================================================


-- [V3-1] 지연일수 구간 정의표 (후보 A/B/C)
-- 구간 경계를 쿼리 안에 CASE WHEN으로 박아 두지 않고 '표'로 만든다.
--   → 경계를 바꾸고 싶으면 이 VALUES 목록만 고치면 아래 쿼리가 모두 따라온다.
-- min_days, max_days 는 양 끝 포함(BETWEEN). 열린 끝은 -9999 / 9999 로 둔다.
-- 후보
--   A (세분, ✅ 확정 2026-11-21): 일찍 21+/11-20/6-10/1-5, 당일, 지연 1-2/3-5/6-10/11+
--   B (단순)     : 일찍 8+/1-7, 당일, 지연 1-3/4-7/8+
--   C (주 단위)   : 일찍 15+/8-14/1-7, 당일, 지연 1-7/8-14/15+
DROP VIEW IF EXISTS v_s3_delay_bins;
CREATE VIEW v_s3_delay_bins AS
SELECT column1 AS bin_option,
       column2 AS bin_order,
       column3 AS delay_bin,
       column4 AS min_days,
       column5 AS max_days
FROM (VALUES
    ('A', 1, 'early_21plus',  -9999, -21),
    ('A', 2, 'early_11_20',     -20, -11),
    ('A', 3, 'early_6_10',      -10,  -6),
    ('A', 4, 'early_1_5',        -5,  -1),
    ('A', 5, 'on_time_day',       0,   0),
    ('A', 6, 'late_1_2',          1,   2),
    ('A', 7, 'late_3_5',          3,   5),
    ('A', 8, 'late_6_10',         6,  10),
    ('A', 9, 'late_11plus',      11, 9999),
    ('B', 1, 'early_8plus',   -9999,  -8),
    ('B', 2, 'early_1_7',        -7,  -1),
    ('B', 3, 'on_time_day',       0,   0),
    ('B', 4, 'late_1_3',          1,   3),
    ('B', 5, 'late_4_7',          4,   7),
    ('B', 6, 'late_8plus',        8, 9999),
    ('C', 1, 'early_15plus',  -9999, -15),
    ('C', 2, 'early_8_14',      -14,  -8),
    ('C', 3, 'early_1_7',        -7,  -1),
    ('C', 4, 'on_time_day',       0,   0),
    ('C', 5, 'late_1_7',          1,   7),
    ('C', 6, 'late_8_14',         8,  14),
    ('C', 7, 'late_15plus',      15, 9999)
);


-- [S3-1] 지연일수 분포 (하루 단위)
-- 구간을 정하기 전에 '날짜 하나하나'의 주문 수와 점수를 먼저 본다.
-- AVG(review_score): 리뷰가 없는 주문은 NULL → AVG가 건너뛴다 (결정 2).
-- AVG(is_one_star): 0/1 플래그의 평균 = 1점 비율.
-- @output: s3_delay_days_distribution
SELECT delay_days,
       COUNT(*)                                   AS n_orders,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS share_of_orders_pct,
       COUNT(review_score)                        AS n_reviewed,
       ROUND(AVG(review_score), 2)                AS avg_review_score,
       ROUND(100.0 * AVG(is_one_star), 2)         AS one_star_rate_pct,
       ROUND(100.0 * AVG(is_low_score), 2)        AS low_score_rate_pct
FROM v_orders_clean
WHERE delay_eligible = 1
GROUP BY delay_days
ORDER BY delay_days;


-- [S3-2] 분포 요약 (백분위수)
-- SQLite에는 PERCENTILE 함수가 없으므로 직접 구한다.
--   ROW_NUMBER()로 delay_days 작은 순 번호를 매기고,
--   번호가 '전체 × p' 에 처음 도달하는 행의 값을 p 백분위수로 본다.
-- @output: s3_delay_days_percentiles
WITH ranked AS (
    SELECT delay_days,
           ROW_NUMBER() OVER (ORDER BY delay_days) AS rn,
           COUNT(*)     OVER ()                    AS n
    FROM v_orders_clean
    WHERE delay_eligible = 1
),
p AS (
    SELECT column1 AS pctile FROM (VALUES (1), (5), (10), (25), (50), (75), (90), (95), (99))
)
SELECT p.pctile,
       MIN(r.delay_days) AS delay_days
FROM p
JOIN ranked r ON r.rn >= r.n * p.pctile / 100.0
GROUP BY p.pctile
ORDER BY p.pctile;


-- [DEC3] 구간 후보 A/B/C 비교 (결정용)
-- 지연 판정 대상 주문을 구간표에 붙인다: delay_days 가 min~max 사이에 들어가는 구간.
-- 한 후보 안에서 구간은 겹치지 않으므로 주문 1건은 후보마다 정확히 1개 구간에 붙는다.
--   (→ 검증 CK3-1에서 후보별 합계 = 지연 판정 대상 주문 수 인지 확인)
-- @output: dec3_delay_bin_options
SELECT b.bin_option,
       b.bin_order,
       b.delay_bin,
       COUNT(*)                            AS n_orders,
       COUNT(o.review_score)               AS n_reviewed,
       ROUND(AVG(o.review_score), 2)       AS avg_review_score,
       ROUND(100.0 * AVG(o.is_one_star), 2)  AS one_star_rate_pct,
       ROUND(100.0 * AVG(o.is_low_score), 2) AS low_score_rate_pct
FROM v_orders_clean o
JOIN v_s3_delay_bins b
  ON o.delay_days BETWEEN b.min_days AND b.max_days
WHERE o.delay_eligible = 1
GROUP BY b.bin_option, b.bin_order, b.delay_bin
ORDER BY b.bin_option, b.bin_order;


-- [S3-3] 구간별 주문 수·평균 점수·1점 비율·1~2점 비율 (대시보드용)
-- ✅ 구간 확정: 후보 A (3단계 결정 1, 2026-11-21. 이유는 docs/notes_ko/analysis_notes.md).
--   구간을 바꾸려면 WHERE의 'A'만 바꾸면 된다.
-- n_one_star, n_low_score 건수도 같이 둔다 (비율만 보면 작은 구간이 과장돼 보임).
-- @output: s3_delay_bin_metrics
SELECT b.bin_order,
       b.delay_bin,
       b.min_days,
       b.max_days,
       COUNT(*)                            AS n_orders,
       ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS share_of_orders_pct,
       COUNT(o.review_score)               AS n_reviewed,
       ROUND(AVG(o.review_score), 2)       AS avg_review_score,
       SUM(o.is_one_star)                  AS n_one_star,
       ROUND(100.0 * AVG(o.is_one_star), 2)  AS one_star_rate_pct,
       SUM(o.is_low_score)                 AS n_low_score,
       ROUND(100.0 * AVG(o.is_low_score), 2) AS low_score_rate_pct
FROM v_orders_clean o
JOIN v_s3_delay_bins b
  ON o.delay_days BETWEEN b.min_days AND b.max_days
WHERE o.delay_eligible = 1
  AND b.bin_option = 'A'
GROUP BY b.bin_order, b.delay_bin, b.min_days, b.max_days
ORDER BY b.bin_order;


-- [V3-2] 고객 주(배송지)별 지표 — 2단계 결정 3
-- v_orders_clean 에는 customer_id 만 있으므로 customers 와 붙여 고객 주를 얻는다.
--   (customers 1행 = customer_id 1개라 JOIN 해도 행이 늘지 않음. 검증 CK3-2)
-- 지연된 주문만의 평균 지연일수(avg_days_late_when_late)도 둔다:
--   CASE WHEN is_late = 1 THEN delay_days END → 지연 아닌 주문은 NULL → AVG가 건너뜀.
DROP VIEW IF EXISTS v_s3_customer_state_metrics;
CREATE VIEW v_s3_customer_state_metrics AS
SELECT c.customer_state,
       COUNT(*)              AS n_orders,
       SUM(o.delay_eligible) AS n_delay_eligible,
       SUM(o.is_late)        AS n_late,
       ROUND(100.0 * SUM(o.is_late) / NULLIF(SUM(o.delay_eligible), 0), 2) AS late_rate_pct,
       ROUND(AVG(CASE WHEN o.is_late = 1 THEN o.delay_days END), 2)        AS avg_days_late_when_late,
       COUNT(o.review_score) AS n_reviewed,
       SUM(o.is_low_score)   AS n_low_score,
       ROUND(100.0 * SUM(o.is_low_score) / NULLIF(COUNT(o.review_score), 0), 2) AS low_score_rate_pct
FROM v_orders_clean o
JOIN customers c ON c.customer_id = o.customer_id
GROUP BY c.customer_state;


-- [S3-4] 고객 주별 지연률 + 초과 지연 건수
-- excess_late = 실제 지연 건수 − 판정 대상 주문 수 × 전체 평균 지연률 (2단계와 같은 정의)
--   SUM(...) OVER () : GROUP BY가 끝난 표 전체의 합 → 전체 평균 지연률을 각 행 옆에 붙인다.
-- @output: s3_customer_state_metrics
SELECT *,
       ROUND(n_late - n_delay_eligible * (1.0 * SUM(n_late) OVER () / SUM(n_delay_eligible) OVER ()), 2) AS excess_late
FROM v_s3_customer_state_metrics
ORDER BY n_orders DESC;


-- [V3-3] 셀러-주문에 고객 주 붙이기 (질문 3의 바탕)
-- v_seller_orders 에는 고객 정보가 없으므로 orders → customers 로 고객 주를 붙인다.
-- route_group: 4개 조합
--   SP 셀러 → SP 고객 / SP 셀러 → 다른 주 고객 / 다른 주 셀러 → 같은 주 고객 / 다른 주 셀러 → 다른 주 고객
-- dest_late_rate: '이 주문의 배송지(고객 주)'로 가는 셀러-주문 전체의 평균 지연률.
--   AVG(is_late) OVER (PARTITION BY 고객 주) : 행을 줄이지 않고 같은 고객 주의 평균을 붙인다.
--   이 값을 주문마다 더하면 '배송지 구성이 같을 때 기대되는 지연 건수'가 된다 (S3-5).
DROP VIEW IF EXISTS v_s3_seller_orders_route;
CREATE VIEW v_s3_seller_orders_route AS
SELECT so.seller_id,
       so.seller_state,
       c.customer_state,
       CASE WHEN so.seller_state = c.customer_state THEN 1 ELSE 0 END AS is_same_state,
       CASE WHEN so.seller_state = 'SP' AND c.customer_state = 'SP' THEN '1_SP_to_SP'
            WHEN so.seller_state = 'SP'                             THEN '2_SP_to_other'
            WHEN so.seller_state = c.customer_state                 THEN '3_nonSP_same_state'
            ELSE                                                         '4_nonSP_other_state'
       END AS route_group,
       so.order_id,
       so.delay_eligible,
       so.delay_days,
       so.is_late,
       so.review_score,
       so.is_low_score,
       AVG(so.is_late) OVER (PARTITION BY c.customer_state) AS dest_late_rate,
       -- 약속 기간(구매 → 예상 도착)과 실제 기간(구매 → 수령), 날짜 단위. 판정 대상이 아니면 NULL.
       --   delay_days = actual_days − promised_days 가 성립한다.
       CASE WHEN so.delay_eligible = 1
            THEN julianday(date(o.order_estimated_delivery_date)) - julianday(date(o.order_purchase_timestamp))
       END AS promised_days,
       CASE WHEN so.delay_eligible = 1
            THEN julianday(date(o.order_delivered_customer_date)) - julianday(date(o.order_purchase_timestamp))
       END AS actual_days
FROM v_seller_orders so
JOIN orders    o ON o.order_id    = so.order_id
JOIN customers c ON c.customer_id = o.customer_id;


-- [S3-5] 경로 조합 4개 비교 (SP 셀러 지연의 이유)
-- 건수(n_*)를 항상 비율 옆에 둔다. 주문이 적은 조합은 비율이 크게 흔들리기 때문.
-- n_expected_late_by_dest: 판정 대상 주문마다 '배송지 평균 지연률'을 더한 값
--   = 이 조합이 '배송지 구성만 같고 지연은 평균인' 셀러들이었다면 나왔을 지연 건수.
--   CASE WHEN delay_eligible = 1 : 판정 대상인 주문만 더한다 (분모와 맞추기).
-- excess_late_vs_dest = 실제 − 배송지 기준 기대값
--   > 0 이면 '어디로 보냈는지'를 감안해도 더 늦었다는 뜻.
-- excess_late (전체 평균 기준)과 나란히 보면, 차이만큼이 배송지 구성으로 설명되는 부분.
-- @output: s3_route_group_metrics
SELECT route_group,
       COUNT(DISTINCT seller_id)  AS n_sellers,
       COUNT(*)                   AS n_orders,
       SUM(delay_eligible)        AS n_delay_eligible,
       SUM(is_late)               AS n_late,
       ROUND(100.0 * SUM(is_late) / NULLIF(SUM(delay_eligible), 0), 2) AS late_rate_pct,
       ROUND(SUM(is_late) - SUM(delay_eligible) * (1.0 * SUM(SUM(is_late)) OVER () / SUM(SUM(delay_eligible)) OVER ()), 2)
                                  AS excess_late,
       ROUND(SUM(CASE WHEN delay_eligible = 1 THEN dest_late_rate END), 2) AS n_expected_late_by_dest,
       ROUND(SUM(is_late) - SUM(CASE WHEN delay_eligible = 1 THEN dest_late_rate END), 2) AS excess_late_vs_dest,
       COUNT(review_score)        AS n_reviewed,
       ROUND(AVG(review_score), 2) AS avg_review_score,
       ROUND(100.0 * AVG(is_low_score), 2) AS low_score_rate_pct
FROM v_s3_seller_orders_route
GROUP BY route_group
ORDER BY route_group;


-- [S3-6] 셀러 주 × 고객 주 전체 경로표 (대시보드 필터·히트맵용)
-- 1행 = (셀러 주, 고객 주) 조합. 조합이 수백 개라 주문 수가 아주 적은 칸이 많다.
--   → 대시보드에서는 n_delay_eligible 로 거르고 봐야 한다 (CSV에는 전부 저장).
-- @output: s3_route_metrics
SELECT seller_state,
       customer_state,
       is_same_state,
       COUNT(*)            AS n_orders,
       SUM(delay_eligible) AS n_delay_eligible,
       SUM(is_late)        AS n_late,
       ROUND(100.0 * SUM(is_late) / NULLIF(SUM(delay_eligible), 0), 2) AS late_rate_pct
FROM v_s3_seller_orders_route
GROUP BY seller_state, customer_state, is_same_state
ORDER BY n_orders DESC;


-- [S3-7] 같은 배송지끼리 비교: SP 셀러 vs '다른 주에서 보낸' 비SP 셀러
-- 질문 3을 한 번 더 확인: 같은 고객 주로 보낸 주문만 놓고 두 셀러 집단을 나란히 본다.
--   → 배송지가 같으면 경로 차이 일부가 통제된다. (같은 주 안의 거리 차이는 남음)
-- 비교 집단에서 '배송지 주의 현지 셀러'는 뺀다 (예: RJ 고객이면 RJ 셀러 제외).
--   현지 셀러는 거리가 짧아 유리하므로, 넣으면 SP 셀러가 불공정하게 나빠 보인다.
--   같은 이유로 고객 주 = SP 는 제외 (SP 셀러가 현지 셀러가 되므로 비교가 성립하지 않음).
-- 지연 = 실제 기간 − 약속 기간 이므로, 지연률 차이가 '약속이 짧아서'인지 '실제로 느려서'인지
--   avg_promised_days / avg_actual_days 로 나눠 본다.
-- 양쪽 모두 판정 대상 주문 100건 이상인 고객 주만 남긴다 (소표본 흔들림 방지. 100건은 임의 기준).
-- 조건부 집계: CASE WHEN 조건 THEN 값 END → 조건이 아닌 행은 NULL → SUM/AVG가 건너뜀.
-- @output: s3_same_dest_sp_vs_other
WITH tagged AS (
    SELECT customer_state,
           CASE WHEN seller_state = 'SP' THEN 'SP' ELSE 'other' END AS grp,
           delay_eligible, is_late, promised_days, actual_days
    FROM v_s3_seller_orders_route
    WHERE customer_state <> 'SP'
      AND is_same_state = 0          -- 현지 셀러 제외
),
by_dest AS (
    SELECT customer_state,
           SUM(CASE WHEN grp = 'SP'    THEN delay_eligible END) AS n_eligible_sp,
           SUM(CASE WHEN grp = 'SP'    THEN is_late END)        AS n_late_sp,
           AVG(CASE WHEN grp = 'SP'    THEN promised_days END)  AS promised_sp,
           AVG(CASE WHEN grp = 'SP'    THEN actual_days END)    AS actual_sp,
           SUM(CASE WHEN grp = 'other' THEN delay_eligible END) AS n_eligible_other,
           SUM(CASE WHEN grp = 'other' THEN is_late END)        AS n_late_other,
           AVG(CASE WHEN grp = 'other' THEN promised_days END)  AS promised_other,
           AVG(CASE WHEN grp = 'other' THEN actual_days END)    AS actual_other
    FROM tagged
    GROUP BY customer_state
)
SELECT customer_state,
       n_eligible_sp,
       n_late_sp,
       ROUND(100.0 * n_late_sp / n_eligible_sp, 2)       AS late_rate_sp_pct,
       n_eligible_other,
       n_late_other,
       ROUND(100.0 * n_late_other / n_eligible_other, 2) AS late_rate_other_pct,
       ROUND(100.0 * n_late_sp / n_eligible_sp - 100.0 * n_late_other / n_eligible_other, 2) AS diff_late_rate_pctpt,
       ROUND(promised_sp, 2)    AS avg_promised_days_sp,
       ROUND(promised_other, 2) AS avg_promised_days_other,
       ROUND(actual_sp, 2)      AS avg_actual_days_sp,
       ROUND(actual_other, 2)   AS avg_actual_days_other
FROM by_dest
WHERE n_eligible_sp >= 100
  AND n_eligible_other >= 100
ORDER BY n_eligible_sp + n_eligible_other DESC;


-- [S3-8] S3-7 의 전체 요약 (배송지 SP 제외, 현지 셀러 제외, 모든 고객 주 합산)
-- 고객 주별로는 건수가 작아 흔들리므로, 합산해서 한 줄로도 본다.
-- 주의: 합산하면 두 집단의 배송지 구성 차이가 다시 섞인다 → S3-7 과 함께 볼 것.
-- @output: s3_sp_vs_other_summary
SELECT CASE WHEN seller_state = 'SP' THEN 'SP' ELSE 'other' END AS seller_group,
       SUM(delay_eligible) AS n_delay_eligible,
       SUM(is_late)        AS n_late,
       ROUND(100.0 * SUM(is_late) / SUM(delay_eligible), 2) AS late_rate_pct,
       ROUND(AVG(promised_days), 2) AS avg_promised_days,
       ROUND(AVG(actual_days), 2)   AS avg_actual_days,
       ROUND(AVG(delay_days), 2)    AS avg_delay_days
FROM v_s3_seller_orders_route
WHERE customer_state <> 'SP'
  AND is_same_state = 0
GROUP BY seller_group
ORDER BY seller_group DESC;


-- =====================================================================
-- [CK3] 검증: 3단계 결과의 합계가 정제 뷰에서 직접 센 값과 같은가?
-- ---------------------------------------------------------------------
-- 같은 숫자를 '집계 결과를 다시 더한 값'과 '정제 뷰에서 바로 센 값' 두 길로 구해 비교한다.
-- 다르면 JOIN에서 행이 늘었거나(중복), 구간표에 빈틈/겹침이 있거나, 빠진 행이 있다는 뜻.
-- =====================================================================


-- [CK3-1] 합계 대조
-- @output: s3_check_totals
WITH bins_by_option AS (
    -- 후보별로 '구간에 붙은 주문 수'와 '지연 구간(min_days > 0)의 주문 수'
    SELECT b.bin_option,
           COUNT(*) AS n_binned,
           SUM(CASE WHEN b.min_days > 0 THEN 1 ELSE 0 END) AS n_binned_late,
           COUNT(o.review_score) AS n_binned_reviewed
    FROM v_orders_clean o
    JOIN v_s3_delay_bins b ON o.delay_days BETWEEN b.min_days AND b.max_days
    WHERE o.delay_eligible = 1
    GROUP BY b.bin_option
),
truth AS (
    -- 정제 뷰에서 직접 센 기준값
    SELECT (SELECT COUNT(*)            FROM v_orders_clean)                       AS n_orders,
           (SELECT SUM(delay_eligible) FROM v_orders_clean)                       AS n_eligible,
           (SELECT SUM(is_late)        FROM v_orders_clean)                       AS n_late,
           (SELECT COUNT(review_score) FROM v_orders_clean WHERE delay_eligible = 1) AS n_eligible_reviewed,
           (SELECT COUNT(*)            FROM v_seller_orders)                      AS n_seller_orders,
           (SELECT SUM(delay_eligible) FROM v_seller_orders)                      AS n_seller_eligible,
           (SELECT SUM(is_late)        FROM v_seller_orders)                      AS n_seller_late,
           (SELECT n_orders FROM v_s2_state_metrics WHERE seller_state = 'SP')    AS n_sp_orders_s2,
           (SELECT n_late   FROM v_s2_state_metrics WHERE seller_state = 'SP')    AS n_sp_late_s2
),
checks AS (
    SELECT 'distribution: sum n_orders = delay-eligible orders' AS check_name,
           (SELECT SUM(n) FROM (SELECT COUNT(*) AS n FROM v_orders_clean
                                WHERE delay_eligible = 1 GROUP BY delay_days)) AS actual,
           (SELECT n_eligible FROM truth) AS expected
    UNION ALL
    SELECT 'bins ' || bin_option || ': sum n_orders = delay-eligible orders (no gap/overlap)',
           n_binned, (SELECT n_eligible FROM truth) FROM bins_by_option
    UNION ALL
    SELECT 'bins ' || bin_option || ': orders in late bins = is_late total',
           n_binned_late, (SELECT n_late FROM truth) FROM bins_by_option
    UNION ALL
    SELECT 'bins ' || bin_option || ': sum n_reviewed = reviewed eligible orders',
           n_binned_reviewed, (SELECT n_eligible_reviewed FROM truth) FROM bins_by_option
    UNION ALL
    SELECT 'customer_state: sum n_orders = v_orders_clean rows',
           (SELECT SUM(n_orders) FROM v_s3_customer_state_metrics), (SELECT n_orders FROM truth)
    UNION ALL
    SELECT 'customer_state: sum n_delay_eligible = v_orders_clean eligible',
           (SELECT SUM(n_delay_eligible) FROM v_s3_customer_state_metrics), (SELECT n_eligible FROM truth)
    UNION ALL
    SELECT 'customer_state: sum n_late = v_orders_clean late',
           (SELECT SUM(n_late) FROM v_s3_customer_state_metrics), (SELECT n_late FROM truth)
    UNION ALL
    SELECT 'route: rows = v_seller_orders rows (no join duplication/loss)',
           (SELECT COUNT(*) FROM v_s3_seller_orders_route), (SELECT n_seller_orders FROM truth)
    UNION ALL
    SELECT 'route: sum n_delay_eligible = v_seller_orders eligible',
           (SELECT SUM(delay_eligible) FROM v_s3_seller_orders_route), (SELECT n_seller_eligible FROM truth)
    UNION ALL
    SELECT 'route: sum n_late = v_seller_orders late',
           (SELECT SUM(is_late) FROM v_s3_seller_orders_route), (SELECT n_seller_late FROM truth)
    UNION ALL
    SELECT 'route: SP groups (1+2) orders = stage-2 SP seller orders',
           (SELECT COUNT(*) FROM v_s3_seller_orders_route WHERE seller_state = 'SP'), (SELECT n_sp_orders_s2 FROM truth)
    UNION ALL
    SELECT 'route: SP groups (1+2) late = stage-2 SP late',
           (SELECT SUM(is_late) FROM v_s3_seller_orders_route WHERE seller_state = 'SP'), (SELECT n_sp_late_s2 FROM truth)
    UNION ALL
    SELECT 'route: missing customer_state',
           (SELECT COUNT(*) FROM v_s3_seller_orders_route WHERE customer_state IS NULL), 0
    UNION ALL
    SELECT 'route: rows where delay_days <> actual_days - promised_days',
           (SELECT COUNT(*) FROM v_s3_seller_orders_route
            WHERE delay_eligible = 1 AND delay_days <> actual_days - promised_days), 0
)
SELECT check_name,
       actual,
       expected,
       CASE WHEN actual = expected THEN 'OK' ELSE 'CHECK' END AS status
FROM checks;


-- [CK3-2] 초과 지연 건수 합 = 0 인가?
-- 초과 건수는 '평균과의 차이'이므로 전체를 더하면 0이 되어야 한다.
--   excess_late          : 고객 주별(S3-4), 경로 조합별(S3-5) 모두 0
--   excess_late_vs_dest  : 기대값을 같은 모집단(v_seller_orders)의 고객 주 평균으로 만들었으므로 0
-- 반올림 전 값으로 더한다 (반올림 오차 제외).
-- @output: s3_check_excess
WITH cs AS (
    SELECT n_late - n_delay_eligible * (1.0 * SUM(n_late) OVER () / SUM(n_delay_eligible) OVER ()) AS excess_late
    FROM v_s3_customer_state_metrics
),
rg AS (
    SELECT SUM(is_late) - SUM(delay_eligible) * (1.0 * SUM(SUM(is_late)) OVER () / SUM(SUM(delay_eligible)) OVER ()) AS excess_late,
           SUM(is_late) - SUM(CASE WHEN delay_eligible = 1 THEN dest_late_rate END) AS excess_late_vs_dest
    FROM v_s3_seller_orders_route
    GROUP BY route_group
)
SELECT 'customer_state' AS table_name, 'excess_late' AS metric, ROUND(SUM(excess_late), 6) AS sum_value FROM cs
UNION ALL
SELECT 'route_group', 'excess_late',         ROUND(SUM(excess_late), 6)         FROM rg
UNION ALL
SELECT 'route_group', 'excess_late_vs_dest', ROUND(SUM(excess_late_vs_dest), 6) FROM rg;
