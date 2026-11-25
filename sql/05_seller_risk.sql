-- =====================================================================
-- 05_seller_risk.sql : 4단계 - 위험 셀러 판정 규칙 백테스트
-- ---------------------------------------------------------------------
-- [구성]
--   Part 1. 셀러 출고 지연 지표의 데이터 품질 점검              (qa4_*)
--   Part 2. 출고 지연 지표를 만들 때 정할 것들의 후보별 영향     (dec4_*)
--   Part 3. 기간 분리 후보별 셀러 수                             (dec4_*)
--   Part 4. 결정 반영: 출고 지연 플래그, 평가 쌍, 보정 쌍 규칙 후보 비교 (dec4_*)
--   Part 5. 시험 쌍 평가 — 고정된 규칙을 한 번만 실행           (s4_*)
--   Part 6. 사후 진단: SP / 비SP 공정성 점검 (규칙 변경 없음)    (s4_fairness_sp)
--   Part 1~3은 결정 전 자료, Part 4~6은 결정(2026-11-21, 11-24) 이후 추가된 부분이다.
--
-- 출고 지연(셀러 책임 구간)의 정의 후보
--   셀러가 택배사에 넘긴 시점(orders.order_delivered_carrier_date)이
--   품목의 출고 기한(order_items.shipping_limit_date)을 넘겼는가.
--   3단계 메모: 고객 수령 기준 지연(is_late)은 예상 도착일 산정 영향을 받으므로
--   셀러 책임 구간을 따로 본다. (docs/notes_ko/analysis_notes.md '4단계 메모')
--
-- 원칙 (누수 방지): 판정 규칙과 기준값은 앞 기간 데이터만으로 정한다.
--
-- 입력: v_seller_orders (셀러 1명 주문, 구매월 2017-01 ~ 2018-08. 결정 6·8)
-- 출력: qa4_*, dec4_* 는 점검·결정용 (대시보드에서 쓰지 않음)
-- 실행 순서: 02_clean_views.sql 먼저 → python scripts/run_sql.py sql/05_seller_risk.sql
-- =====================================================================


-- [V4-0] 출고 지연 점검용 기초 뷰 (1행 = 셀러 1명 주문 1건)
-- 아직 아무 결정도 반영하지 않은 '원재료'만 모은다. 후보마다 필요한 날짜를 모두 붙여 둔다.
-- 출고 기한은 품목 단위이므로 주문 단위로 MIN(가장 이른 기한), MAX(가장 늦은 기한),
--   서로 다른 기한 개수를 같이 붙인다. → Part 2에서 두 방법을 비교한다.
DROP VIEW IF EXISTS v_s4_ship_base;
CREATE VIEW v_s4_ship_base AS
WITH limits AS (
    SELECT order_id,
           MIN(shipping_limit_date)            AS limit_min,
           MAX(shipping_limit_date)            AS limit_max,
           COUNT(DISTINCT shipping_limit_date) AS n_distinct_limits
    FROM order_items
    GROUP BY order_id
)
SELECT s.seller_id,
       s.seller_state,
       s.order_id,
       s.purchase_month,
       s.order_status,
       o.order_purchase_timestamp      AS purchase_ts,
       o.order_approved_at             AS approved_ts,
       o.order_delivered_carrier_date  AS carrier_ts,
       o.order_delivered_customer_date AS customer_ts,
       l.limit_min,
       l.limit_max,
       l.n_distinct_limits
FROM v_seller_orders s
JOIN orders o ON o.order_id = s.order_id
JOIN limits l ON l.order_id = s.order_id;


-- =====================================================================
-- Part 1. 데이터 품질 점검
-- =====================================================================


-- [QA4-1] 결측: 상태별로 택배 인계일·결제 승인일·출고 기한이 빠진 주문 수
-- 왜: 인계일이 없으면 출고 지연을 판정할 수 없다. 어떤 상태에서 빠지는지 보면
--     '아직 출고 전이라 없는 것'(정상)인지 '기록 누락'(이상)인지 구분할 수 있다.
-- COUNT(컬럼)은 NULL을 세지 않으므로 COUNT(*) - COUNT(컬럼) = NULL 건수.
-- @output: qa4_missing_by_status
SELECT order_status,
       COUNT(*)                         AS n_orders,
       COUNT(*) - COUNT(carrier_ts)     AS n_carrier_null,
       COUNT(*) - COUNT(approved_ts)    AS n_approved_null,
       COUNT(*) - COUNT(limit_min)      AS n_limit_null,
       COUNT(carrier_ts)                AS n_carrier_present
FROM v_s4_ship_base
GROUP BY order_status
ORDER BY n_orders DESC;


-- [QA4-2] 이상치: 인계일이 있는 주문에서 날짜 순서가 이상한 경우
-- 왜: 정상 흐름은 구매 → 승인 → (출고 기한 이전) 인계 → 고객 수령.
--     순서가 뒤집힌 행은 기록 오류일 수 있으므로 몇 건인지, 서로 겹치는지 본다.
-- 플래그는 서로 겹칠 수 있다 (한 주문이 두 가지에 동시에 해당 가능).
-- '승인 전 인계'는 같은 날짜 안에서 시각만 앞선 경우와, 날짜 자체가 앞선 경우를 나눈다.
-- @output: qa4_anomaly_flags
WITH f AS (
    SELECT *,
           CASE WHEN carrier_ts < purchase_ts THEN 1 ELSE 0 END                AS carrier_before_purchase,
           CASE WHEN carrier_ts < approved_ts THEN 1 ELSE 0 END                AS carrier_before_approval,
           CASE WHEN carrier_ts < approved_ts
                 AND date(carrier_ts) = date(approved_ts) THEN 1 ELSE 0 END    AS carrier_before_approval_same_day,
           CASE WHEN customer_ts < carrier_ts THEN 1 ELSE 0 END                AS customer_before_carrier,
           CASE WHEN limit_min < purchase_ts THEN 1 ELSE 0 END                 AS limit_before_purchase,
           CASE WHEN limit_min < approved_ts THEN 1 ELSE 0 END                 AS limit_before_approval
    FROM v_s4_ship_base
    WHERE carrier_ts IS NOT NULL
)
SELECT 'carrier_present (base)'               AS check_name, COUNT(*) AS n_orders FROM f
UNION ALL SELECT 'carrier < purchase',               SUM(carrier_before_purchase) FROM f
UNION ALL SELECT 'carrier < approval',               SUM(carrier_before_approval) FROM f
UNION ALL SELECT '  of which same calendar day',     SUM(carrier_before_approval_same_day) FROM f
UNION ALL SELECT 'customer < carrier',               SUM(customer_before_carrier) FROM f
UNION ALL SELECT 'limit < purchase',                 SUM(limit_before_purchase) FROM f
UNION ALL SELECT 'limit < approval',                 SUM(limit_before_approval) FROM f
UNION ALL SELECT 'carrier<purchase AND carrier<approval',
                 SUM(carrier_before_purchase * carrier_before_approval) FROM f
UNION ALL SELECT 'any of carrier<purchase / customer<carrier',
                 SUM(MAX(carrier_before_purchase, customer_before_carrier)) FROM f;


-- [QA4-3] 이상치가 생긴 구매월
-- 왜: 오류가 특정 시기에 몰려 있으면 시스템 기록 방식 변경 같은 원인일 수 있고,
--     기간 분리(Part 3)에서 앞/뒤 기간 중 한쪽에만 영향을 줄 수 있다.
-- @output: qa4_anomaly_by_month
SELECT purchase_month,
       COUNT(*)                                                     AS n_carrier_present,
       SUM(CASE WHEN carrier_ts < purchase_ts THEN 1 ELSE 0 END)    AS n_carrier_before_purchase,
       SUM(CASE WHEN carrier_ts < approved_ts THEN 1 ELSE 0 END)    AS n_carrier_before_approval
FROM v_s4_ship_base
WHERE carrier_ts IS NOT NULL
GROUP BY purchase_month
ORDER BY purchase_month;


-- [QA4-4] 출고 지연일수 분포 (백분위)
-- ship_delay_days = date(인계) - date(출고 기한).  음수 = 기한 전 출고, 0 = 기한 당일, 양수 = 늦게 출고
-- 왜: 극단값(몇 달 늦은 출고)이 있는지, 기한 대비 보통 며칠 여유가 있는지 본다.
-- 대상: 인계일 있음 + 구매 전 인계가 아님 (구매 전 인계는 지연일수 자체가 의미 없음)
-- 백분위는 3단계와 같은 방식: 작은 순 번호(rn)가 n × p% 이상인 첫 값.
-- @output: qa4_ship_delay_percentiles
WITH d AS (
    SELECT CAST(julianday(date(carrier_ts)) - julianday(date(limit_min)) AS INTEGER) AS ship_delay_days
    FROM v_s4_ship_base
    WHERE carrier_ts IS NOT NULL
      AND carrier_ts >= purchase_ts
),
ranked AS (
    SELECT ship_delay_days,
           ROW_NUMBER() OVER (ORDER BY ship_delay_days) AS rn,
           COUNT(*)     OVER ()                         AS n
    FROM d
),
p AS (
    SELECT column1 AS pctile FROM (VALUES (0), (1), (5), (10), (25), (50), (75), (90), (95), (99), (100))
)
SELECT p.pctile,
       MIN(r.ship_delay_days) AS ship_delay_days
FROM p
JOIN ranked r ON r.rn >= MAX(1, r.n * p.pctile / 100.0)
GROUP BY p.pctile
ORDER BY p.pctile;


-- [QA4-5] 극단적으로 늦은 출고: 지연일수 구간별 주문 수
-- 왜: '극단값'의 경계를 정하려면 꼬리가 얼마나 긴지 건수로 봐야 한다.
-- @output: qa4_ship_delay_tail
WITH d AS (
    SELECT CAST(julianday(date(carrier_ts)) - julianday(date(limit_min)) AS INTEGER) AS ship_delay_days
    FROM v_s4_ship_base
    WHERE carrier_ts IS NOT NULL
      AND carrier_ts >= purchase_ts
)
SELECT CASE WHEN ship_delay_days <= 0  THEN '0. on or before limit date'
            WHEN ship_delay_days <= 3  THEN '1. late 1-3 days'
            WHEN ship_delay_days <= 7  THEN '2. late 4-7 days'
            WHEN ship_delay_days <= 14 THEN '3. late 8-14 days'
            WHEN ship_delay_days <= 30 THEN '4. late 15-30 days'
            WHEN ship_delay_days <= 60 THEN '5. late 31-60 days'
            ELSE                            '6. late 61+ days' END AS ship_delay_band,
       COUNT(*) AS n_orders
FROM d
GROUP BY ship_delay_band
ORDER BY ship_delay_band;


-- [QA4-5b] 출고 기한 자체가 이상하게 긴 주문 (기한 − 구매일)
-- 왜: QA4-4의 0백분위가 −1,054일 → 기한이 구매 후 몇 년 뒤로 찍힌 주문이 있다.
--     기한이 비정상적으로 길면 그 주문은 사실상 '절대 지연될 수 없는' 주문이 된다.
-- 기한 < 승인 주문(QA4-2, 승인이 늦게 찍힌 경우)도 같이 지연 건수를 본다.
-- @output: qa4_limit_length_tail
SELECT CASE WHEN limit_min < approved_ts                                  THEN '0. limit before approval'
            WHEN julianday(limit_min) - julianday(purchase_ts) <= 30      THEN '1. limit within 30 days'
            WHEN julianday(limit_min) - julianday(purchase_ts) <= 60      THEN '2. limit 31-60 days'
            WHEN julianday(limit_min) - julianday(purchase_ts) <= 365     THEN '3. limit 61-365 days'
            ELSE                                                               '4. limit 366+ days' END AS limit_length_band,
       COUNT(*)                                                               AS n_orders,
       COUNT(carrier_ts)                                                      AS n_with_carrier,
       SUM(CASE WHEN date(carrier_ts) > date(limit_min) THEN 1 ELSE 0 END)    AS n_late_date
FROM v_s4_ship_base
GROUP BY limit_length_band
ORDER BY limit_length_band;


-- [QA4-6] 출고 기한의 '시각' 정보가 의미 있는가
-- 왜: 1단계 결정 4에서는 예상 도착일이 항상 00:00:00 이라 날짜 비교를 택했다.
--     출고 기한도 그런지, 아니면 실제 시각(승인 시각 + N일 같은)이 들어 있는지 본다.
-- 품목 단위 (order_items 전체, 기간 내 셀러 1명 주문)
-- @output: qa4_limit_time_info
SELECT COUNT(*)                                                                   AS n_items,
       SUM(CASE WHEN substr(i.shipping_limit_date, 12) = '00:00:00' THEN 1 ELSE 0 END) AS n_limit_midnight,
       SUM(CASE WHEN substr(i.shipping_limit_date, 12) = substr(b.approved_ts, 12)
                THEN 1 ELSE 0 END)                                                AS n_limit_time_eq_approval_time,
       SUM(CASE WHEN substr(b.carrier_ts, 12) = '00:00:00' THEN 1 ELSE 0 END)     AS n_carrier_midnight,
       COUNT(b.carrier_ts)                                                        AS n_items_with_carrier
FROM order_items i
JOIN v_s4_ship_base b ON b.order_id = i.order_id;


-- =====================================================================
-- Part 2. 결정할 것들의 후보별 영향
-- =====================================================================


-- [DEC4-1] 품목별 기한을 주문 단위로 합치는 방법: 기한이 품목마다 다른 주문이 몇 건인가
-- 왜: 다르지 않다면 MIN/MAX 선택은 결과에 영향이 없다.
-- 셀러 1명 주문(분석 대상)과 셀러 여러 명 주문(결정 6으로 셀러 지표에서 제외)을 나눠 센다.
-- 날짜까지 다른 경우(시각만 다른 것 제외)도 따로 센다.
-- @output: dec4_limit_merge_impact
WITH per_order AS (
    SELECT i.order_id,
           c.n_sellers,
           COUNT(DISTINCT i.shipping_limit_date)       AS n_distinct_ts,
           COUNT(DISTINCT date(i.shipping_limit_date)) AS n_distinct_dates
    FROM order_items i
    JOIN v_orders_clean c ON c.order_id = i.order_id
    GROUP BY i.order_id, c.n_sellers
)
SELECT CASE WHEN n_sellers = 1 THEN 'single-seller (analysis scope)'
            ELSE 'multi-seller (excluded, decision 6)' END       AS order_group,
       COUNT(*)                                                  AS n_orders,
       SUM(CASE WHEN n_distinct_ts    > 1 THEN 1 ELSE 0 END)     AS n_limits_differ_ts,
       SUM(CASE WHEN n_distinct_dates > 1 THEN 1 ELSE 0 END)     AS n_limits_differ_date
FROM per_order
GROUP BY order_group;


-- [DEC4-2] 날짜 비교 vs 시각 비교
-- 왜: 시각 비교는 '기한 당일, 기한 시각보다 몇 시간 늦게 인계'를 지연으로 센다.
--     날짜 비교는 그날 안에 넘기면 지연이 아니다. 두 방식의 차이 = 기한 당일 늦은 시각 인계.
-- 대상: 인계일 있음 + 구매 전 인계 아님 (이상치 처리는 DEC4-3에서 따로 비교)
-- @output: dec4_date_vs_time
WITH d AS (
    SELECT CASE WHEN carrier_ts > limit_min             THEN 1 ELSE 0 END AS late_time,
           CASE WHEN date(carrier_ts) > date(limit_min) THEN 1 ELSE 0 END AS late_date
    FROM v_s4_ship_base
    WHERE carrier_ts IS NOT NULL
      AND carrier_ts >= purchase_ts
)
SELECT COUNT(*)                                                      AS n_orders,
       SUM(late_time)                                                AS n_late_time,
       ROUND(100.0 * AVG(late_time), 2)                              AS late_time_pct,
       SUM(late_date)                                                AS n_late_date,
       ROUND(100.0 * AVG(late_date), 2)                              AS late_date_pct,
       SUM(CASE WHEN late_time = 1 AND late_date = 0 THEN 1 ELSE 0 END) AS n_same_day_after_limit_time
FROM d;


-- [DEC4-3] 이상치·상태 처리 후보별 판정 대상과 출고 지연 건수
-- 후보
--   A. 인계일 있는 주문 전부 (상태 무관, 취소됐지만 인계된 주문 포함)
--   B. A − 명백한 날짜 오류 (구매 전 인계, 수령 < 인계)  ← 1단계 결정 3과 같은 기준
--   C. B − 승인 전 인계
--   D. B 중 취소되지 않은 주문만 (delivered + shipped 등)
-- 지연 건수는 날짜 비교/시각 비교 둘 다 보여준다 (DEC4-2와 조합 판단용).
-- 셀러 수: 후보에 따라 판정 대상 주문이 1건도 없게 되는 셀러가 생기는지 본다.
-- @output: dec4_anomaly_options
WITH f AS (
    SELECT seller_id,
           is_canceled_order,
           CASE WHEN carrier_ts < purchase_ts OR customer_ts < carrier_ts THEN 1 ELSE 0 END AS clear_error,
           CASE WHEN carrier_ts < approved_ts THEN 1 ELSE 0 END                             AS before_approval,
           CASE WHEN carrier_ts > limit_min             THEN 1 ELSE 0 END                   AS late_time,
           CASE WHEN date(carrier_ts) > date(limit_min) THEN 1 ELSE 0 END                   AS late_date
    FROM (SELECT b.*,
                 CASE WHEN b.order_status IN ('canceled', 'unavailable') THEN 1 ELSE 0 END AS is_canceled_order
          FROM v_s4_ship_base b)
    WHERE carrier_ts IS NOT NULL
),
opts AS (
    SELECT 'A' AS opt, 'all with carrier date'               AS description, f.* FROM f
    UNION ALL SELECT 'B', 'A minus clear date errors',          f.* FROM f WHERE clear_error = 0
    UNION ALL SELECT 'C', 'B minus carrier before approval',    f.* FROM f WHERE clear_error = 0 AND before_approval = 0
    UNION ALL SELECT 'D', 'B, non-canceled orders only',        f.* FROM f WHERE clear_error = 0 AND is_canceled_order = 0
)
SELECT opt,
       description,
       COUNT(*)                          AS n_orders,
       SUM(is_canceled_order)            AS n_canceled_included,
       SUM(late_date)                    AS n_late_date,
       ROUND(100.0 * AVG(late_date), 2)  AS late_date_pct,
       SUM(late_time)                    AS n_late_time,
       ROUND(100.0 * AVG(late_time), 2)  AS late_time_pct,
       COUNT(DISTINCT seller_id)         AS n_sellers
FROM opts
GROUP BY opt, description
ORDER BY opt;


-- [DEC4-4] 승인 전 인계 주문은 출고 지연 판정에 영향을 주는가
-- 왜: 승인 전 인계는 '승인 기록이 늦게 찍힌 것'일 가능성이 있다(대부분 같은 날, QA4-2).
--     이 주문들이 지연으로 많이 잡히는지 보면 C를 택할 근거가 되는지 판단할 수 있다.
-- 대상: 후보 B (명백한 날짜 오류 제외)
-- @output: dec4_before_approval_late
SELECT CASE WHEN carrier_ts < approved_ts THEN 'carrier before approval'
            ELSE 'normal order' END                                     AS group_name,
       COUNT(*)                                                         AS n_orders,
       SUM(CASE WHEN date(carrier_ts) > date(limit_min) THEN 1 ELSE 0 END) AS n_late_date,
       ROUND(100.0 * AVG(CASE WHEN date(carrier_ts) > date(limit_min) THEN 1 ELSE 0 END), 2) AS late_date_pct
FROM v_s4_ship_base
WHERE carrier_ts IS NOT NULL
  -- 명백한 날짜 오류 제외. 수령일이 NULL(shipped 등)이면 '수령 < 인계'를 검사할 수 없으므로 통과시킨다.
  -- 주의: NOT (... OR customer_ts < carrier_ts) 로 쓰면 수령일 NULL 행에서 결과가 NULL이 되어 행이 빠진다.
  AND carrier_ts >= purchase_ts
  AND (customer_ts IS NULL OR customer_ts >= carrier_ts)
GROUP BY group_name;


-- =====================================================================
-- Part 3. 기간 분리 후보
-- =====================================================================


-- [QA4-7] 월별 주문 수·출고 지연률·고객 지연률
-- 왜: 기간을 어디서 자를지 정하려면 월별 주문량(셀러 수)과 지표 수준이
--     특정 달에 튀는지(블랙프라이데이, 파업 등) 알아야 한다.
-- 출고 지연은 DEC4-3 후보 B + 날짜 비교 기준 (임시. 결정 전 참고용)
-- @output: qa4_monthly_rates
SELECT b.purchase_month,
       COUNT(*)                                                       AS n_orders,
       COUNT(DISTINCT b.seller_id)                                    AS n_sellers,
       SUM(CASE WHEN b.carrier_ts IS NOT NULL
                 AND b.carrier_ts >= b.purchase_ts
                 AND (b.customer_ts IS NULL OR b.customer_ts >= b.carrier_ts)   -- 수령일 NULL은 통과 (DEC4-4 주의 참고)
                THEN 1 ELSE 0 END)                                    AS n_ship_eligible,
       ROUND(100.0 * AVG(CASE WHEN b.carrier_ts IS NULL
                                OR b.carrier_ts < b.purchase_ts OR b.customer_ts < b.carrier_ts THEN NULL
                              WHEN date(b.carrier_ts) > date(b.limit_min) THEN 1 ELSE 0 END), 2) AS ship_late_pct,
       ROUND(100.0 * AVG(s.is_late), 2)                               AS customer_late_pct
FROM v_s4_ship_base b
JOIN v_seller_orders s ON s.order_id = b.order_id
GROUP BY b.purchase_month
ORDER BY b.purchase_month;


-- [V4-1] 기간 분리 후보 정의표
-- 구간 경계를 표로 둔다 (3단계 V3-1과 같은 방식). 구매월 기준, 양 끝 포함.
--   S1: 앞 2017-01~2017-12 (12개월) / 뒤 2018-01~2018-08 (8개월)
--   S2: 앞 2017-01~2018-02 (14개월) / 뒤 2018-03~2018-08 (6개월)
--   S3: 2단계 검증 (보정 쌍 + 시험 쌍)
--       보정 쌍 S3a: 앞 2017-01~2017-06 / 뒤 2017-07~2017-12  → 기준값을 고르는 데만 사용
--       시험 쌍 S3b: 앞 2017-07~2017-12 / 뒤 2018-01~2018-06  → 고정된 규칙을 한 번만 평가
DROP VIEW IF EXISTS v_s4_period_options;
CREATE VIEW v_s4_period_options AS
SELECT column1 AS split_option,
       column2 AS front_start, column3 AS front_end,
       column4 AS back_start,  column5 AS back_end
FROM (VALUES
    ('S1',  '2017-01', '2017-12', '2018-01', '2018-08'),
    ('S2',  '2017-01', '2018-02', '2018-03', '2018-08'),
    ('S3a', '2017-01', '2017-06', '2017-07', '2017-12'),
    ('S3b', '2017-07', '2017-12', '2018-01', '2018-06')
);


-- [DEC4-5] 기간 분리 후보별: 앞/뒤 기간 셀러 수, 두 기간 모두 주문이 있는 셀러 수
-- 왜: 백테스트는 '앞 기간에 판정 → 뒤 기간에 실제로 나빠졌나'를 보므로
--     두 기간 모두 주문이 있어야 평가할 수 있다. 최소 주문 수(1/5/10/20건)별로 센다.
-- 셀러별로 앞/뒤 기간 주문 수를 SUM(CASE ...)로 한 행에 펼친 뒤 조건별로 센다.
-- @output: dec4_period_seller_counts
WITH per_seller AS (
    SELECT p.split_option,
           s.seller_id,
           SUM(CASE WHEN s.purchase_month BETWEEN p.front_start AND p.front_end THEN 1 ELSE 0 END) AS n_front,
           SUM(CASE WHEN s.purchase_month BETWEEN p.back_start  AND p.back_end  THEN 1 ELSE 0 END) AS n_back
    FROM v_s4_period_options p
    JOIN v_seller_orders s
      ON s.purchase_month BETWEEN p.front_start AND p.back_end
    GROUP BY p.split_option, s.seller_id
)
SELECT split_option,
       SUM(n_front)                                                   AS n_front_orders,
       SUM(n_back)                                                    AS n_back_orders,
       SUM(CASE WHEN n_front >= 1 THEN 1 ELSE 0 END)                  AS n_sellers_front,
       SUM(CASE WHEN n_back  >= 1 THEN 1 ELSE 0 END)                  AS n_sellers_back,
       SUM(CASE WHEN n_front >= 1  AND n_back >= 1  THEN 1 ELSE 0 END) AS n_both_1plus,
       SUM(CASE WHEN n_front >= 5  AND n_back >= 5  THEN 1 ELSE 0 END) AS n_both_5plus,
       SUM(CASE WHEN n_front >= 10 AND n_back >= 10 THEN 1 ELSE 0 END) AS n_both_10plus,
       SUM(CASE WHEN n_front >= 20 AND n_back >= 20 THEN 1 ELSE 0 END) AS n_both_20plus,
       SUM(CASE WHEN n_front = 0   AND n_back >= 1  THEN 1 ELSE 0 END) AS n_new_in_back
FROM per_seller
GROUP BY split_option
ORDER BY split_option;


-- [DEC4-6] 누수 점검: 앞 기간에 구매했지만 결과(인계·수령)가 뒤 기간 시작 이후에 기록된 주문
-- 왜: 구매월로 기간을 나누면, 앞 기간 마지막 주문의 결과는 분할 시점 뒤에야 알 수 있다.
--     '분할 시점에 실제로 알 수 있었던 정보만 쓴다'를 엄격히 지키려면 이 주문들을
--     앞 기간 지표에서 빼거나, 결과 시각 기준 컷오프를 써야 한다. 그 규모를 본다.
-- 비교: 날짜 문자열 'YYYY-MM-DD ...' >= 'YYYY-MM' 은 해당 월 1일 이후를 뜻한다 (dq13: 형식 일정).
-- @output: dec4_period_leakage_check
SELECT p.split_option,
       COUNT(*)                                                                  AS n_front_orders,
       SUM(CASE WHEN o.order_delivered_carrier_date  >= p.back_start THEN 1 ELSE 0 END) AS n_carrier_after_cutoff,
       SUM(CASE WHEN o.order_delivered_customer_date >= p.back_start THEN 1 ELSE 0 END) AS n_customer_after_cutoff,
       SUM(CASE WHEN r.review_answer_timestamp      >= p.back_start THEN 1 ELSE 0 END) AS n_review_after_cutoff
FROM v_s4_period_options p
JOIN v_seller_orders s ON s.purchase_month BETWEEN p.front_start AND p.front_end
JOIN orders o ON o.order_id = s.order_id
LEFT JOIN (SELECT order_id, MAX(review_answer_timestamp) AS review_answer_timestamp
           FROM order_reviews GROUP BY order_id) r ON r.order_id = s.order_id
GROUP BY p.split_option
ORDER BY p.split_option;


-- =====================================================================
-- Part 4. 결정 반영 (2026-11-21 확정, docs/notes_ko/analysis_notes.md '4단계 결정 사항')
-- ---------------------------------------------------------------------
--   결정 1: 출고 지연은 날짜 비교. date(인계) > date(출고 기한)
--   결정 2: 판정 대상 = 인계일 있음 − 명백한 날짜 오류 − 인계 < 승인 − 기한이 구매 후 60일 초과
--           (취소됐지만 인계된 주문은 유지)
--   결정 3: 기간 분리 S3 (보정 쌍에서 기준값 결정 → 시험 쌍에서 한 번만 평가), 기간별 최소 10건
--   결정 4: 앞 기간 마지막 1개월은 완충 기간으로 비움 (두 쌍 모두)
--   결정 5: 나빠짐 = 뒤 기간 출고 지연 초과 건수 (기대값 = 뒤 기간 플랫폼 평균 비율)
--           규칙 입력 = 앞 기간 지표(출고 지연, 취소, 저평점)만
-- =====================================================================


-- [V4-2] 셀러-주문 + 출고 지연 플래그 (1행 = 셀러 1명 주문 1건)
-- ship_eligible: 결정 2의 판정 대상이면 1, 아니면 0
-- is_ship_late : 판정 대상일 때만 0/1, 아니면 NULL (02의 is_late 와 같은 규칙 → AVG = 지연률)
-- 승인일이 NULL(14건)이면 '인계 < 승인'을 검사할 수 없으므로 통과시킨다 (IS NULL OR ...).
DROP VIEW IF EXISTS v_s4_seller_orders;
CREATE VIEW v_s4_seller_orders AS
WITH e AS (
    SELECT b.*,
           CASE WHEN b.carrier_ts IS NOT NULL
                 AND b.carrier_ts >= b.purchase_ts                              -- 구매 전 인계 제외
                 AND (b.customer_ts IS NULL OR b.customer_ts >= b.carrier_ts)   -- 수령 < 인계 제외
                 AND (b.approved_ts IS NULL OR b.carrier_ts >= b.approved_ts)   -- 승인 전 인계 제외
                 AND julianday(b.limit_min) - julianday(b.purchase_ts) <= 60    -- 기한 60일 초과 제외
                THEN 1 ELSE 0 END AS ship_eligible
    FROM v_s4_ship_base b
)
SELECT e.seller_id,
       e.seller_state,
       e.order_id,
       e.purchase_month,
       s.is_canceled,
       s.is_low_score,
       e.ship_eligible,
       CASE WHEN e.ship_eligible = 1
            THEN CASE WHEN date(e.carrier_ts) > date(e.limit_min) THEN 1 ELSE 0 END
       END AS is_ship_late
FROM e
JOIN v_seller_orders s ON s.order_id = e.order_id;


-- [V4-3] 평가 쌍 정의표 (결정 3·4)
-- 앞 기간 = front_start ~ front_end, 완충 = buffer_month (어디에도 쓰지 않음), 뒤 기간 = back_start ~ back_end
--   S3a 보정 쌍: 앞 2017-01~05 | 완충 2017-06 | 뒤 2017-07~12   → 규칙·기준값 선택에만 사용
--   S3b 시험 쌍: 앞 2017-07~11 | 완충 2017-12 | 뒤 2018-01~06   → 고른 규칙을 한 번만 평가
DROP VIEW IF EXISTS v_s4_pairs;
CREATE VIEW v_s4_pairs AS
SELECT column1 AS pair,
       column2 AS front_start, column3 AS front_end,
       column4 AS buffer_month,
       column5 AS back_start,  column6 AS back_end
FROM (VALUES
    ('S3a', '2017-01', '2017-05', '2017-06', '2017-07', '2017-12'),
    ('S3b', '2017-07', '2017-11', '2017-12', '2018-01', '2018-06')
);


-- [V4-4] 쌍 × 셀러 지표 (1행 = 쌍 1개 × 셀러 1명)
-- 앞 기간: 주문 수, 출고 지연률, 출고 지연 초과 건수, 취소율, 저평점률  ← 규칙 입력
-- 뒤 기간: 출고 판정 대상 수, 출고 지연 건수, 출고 지연 초과 건수       ← 라벨 (평가에만 사용)
-- 초과 건수 = 실제 지연 − 판정 대상 수 × '그 기간' 플랫폼 평균 지연률
--   앞 초과는 앞 기간 평균, 뒤 초과(라벨)는 뒤 기간 평균을 쓴다 (결정 5).
--   플랫폼 평균은 최소 주문 수와 무관하게 그 기간의 모든 셀러 1명 주문으로 계산.
-- is_front_eligible: 앞 주문 10건 이상 → 기준값(백분위)은 이 셀러들로만 정한다 (앞 기간 정보만)
-- is_evaluated     : 위 + 뒤 출고 판정 대상 10건 이상 → 정밀도·재현율 계산 대상
DROP VIEW IF EXISTS v_s4_pair_seller;
CREATE VIEW v_s4_pair_seller AS
WITH tagged AS (
    SELECT p.pair, o.*,
           CASE WHEN o.purchase_month BETWEEN p.front_start AND p.front_end THEN 'front'
                WHEN o.purchase_month BETWEEN p.back_start  AND p.back_end  THEN 'back'
           END AS period
    FROM v_s4_pairs p
    JOIN v_s4_seller_orders o ON o.purchase_month BETWEEN p.front_start AND p.back_end
),
platform AS (
    SELECT pair,
           AVG(CASE WHEN period = 'front' THEN is_ship_late END) AS front_ship_rate,
           AVG(CASE WHEN period = 'back'  THEN is_ship_late END) AS back_ship_rate
    FROM tagged
    WHERE period IS NOT NULL
    GROUP BY pair
),
per_seller AS (
    SELECT pair, seller_id, seller_state,
           SUM(period = 'front')                                         AS f_orders,
           SUM(CASE WHEN period = 'front' THEN ship_eligible END)        AS f_ship_n,
           SUM(CASE WHEN period = 'front' THEN is_ship_late END)         AS f_ship_late,
           AVG(CASE WHEN period = 'front' THEN is_ship_late END)         AS f_ship_rate,
           AVG(CASE WHEN period = 'front' THEN is_canceled END)          AS f_cancel_rate,
           AVG(CASE WHEN period = 'front' THEN is_low_score END)         AS f_low_rate,
           SUM(CASE WHEN period = 'back'  THEN ship_eligible END)        AS b_ship_n,
           SUM(CASE WHEN period = 'back'  THEN is_ship_late END)         AS b_ship_late
    FROM tagged
    WHERE period IS NOT NULL      -- 완충 월은 여기서 빠진다
    GROUP BY pair, seller_id, seller_state
)
SELECT s.*,
       pl.front_ship_rate,
       pl.back_ship_rate,
       s.f_ship_late - s.f_ship_n * pl.front_ship_rate AS f_ship_excess,
       s.b_ship_late - s.b_ship_n * pl.back_ship_rate  AS b_ship_excess,
       CASE WHEN s.f_orders >= 10 THEN 1 ELSE 0 END                         AS is_front_eligible,
       CASE WHEN s.f_orders >= 10 AND s.b_ship_n >= 10 THEN 1 ELSE 0 END    AS is_evaluated
FROM per_seller s
JOIN platform pl ON pl.pair = s.pair;



-- [DEC4-7] 쌍별 셀러 수 (결정 3·4 반영: 완충 1개월, 기간별 최소 10건)
-- 시험 쌍(S3b)은 '몇 명인지'만 센다. 라벨(뒤 기간 초과 건수)은 규칙을 고른 뒤에만 본다.
-- @output: dec4_pair_seller_counts
SELECT pair,
       SUM(f_orders)                                   AS n_front_orders,
       SUM(b_ship_n)                                   AS n_back_ship_eligible,
       ROUND(100.0 * MAX(front_ship_rate), 2)          AS front_platform_ship_late_pct,
       SUM(is_front_eligible)                          AS n_sellers_front_10plus,
       SUM(CASE WHEN b_ship_n >= 10 THEN 1 ELSE 0 END) AS n_sellers_back_10plus,
       SUM(is_evaluated)                               AS n_sellers_evaluated
FROM v_s4_pair_seller
GROUP BY pair
ORDER BY pair;


-- [DEC4-8] 완충 후 남은 누수: 앞 기간 주문인데 결과가 뒤 기간 시작 이후에 기록된 건수
-- 왜: 완충 1개월로 대부분 막히지만 0이 아닐 수 있다. 남은 규모를 README 한계에 적기 위해 센다.
-- 리뷰는 대표 리뷰가 아니라 주문의 가장 늦은 응답 시각으로 본다 (보수적으로).
-- @output: dec4_pair_leakage_check
SELECT p.pair,
       COUNT(*)                                                                         AS n_front_orders,
       SUM(CASE WHEN o.order_delivered_carrier_date  >= p.back_start THEN 1 ELSE 0 END) AS n_carrier_after_cutoff,
       SUM(CASE WHEN o.order_delivered_customer_date >= p.back_start THEN 1 ELSE 0 END) AS n_customer_after_cutoff,
       SUM(CASE WHEN r.last_answer                  >= p.back_start THEN 1 ELSE 0 END) AS n_review_after_cutoff
FROM v_s4_pairs p
JOIN v_s4_seller_orders s ON s.purchase_month BETWEEN p.front_start AND p.front_end
JOIN orders o ON o.order_id = s.order_id
LEFT JOIN (SELECT order_id, MAX(review_answer_timestamp) AS last_answer
           FROM order_reviews GROUP BY order_id) r ON r.order_id = s.order_id
GROUP BY p.pair
ORDER BY p.pair;


-- [DEC4-9] 보정 쌍(S3a) 라벨 분포: 나빠짐 기준 k별 양성 셀러 수
-- 라벨: 뒤 기간 출고 지연 초과 건수 > k  (k = 0이면 기대보다 조금이라도 더 늦음)
-- 왜: 결정 5는 초과 건수를 쓰기로 했지만 k는 정하지 않았다. k에 따라 양성 비율이 달라진다.
-- @output: dec4_calib_label_k
SELECT k.label_k,
       COUNT(*)                                                       AS n_evaluated,
       SUM(CASE WHEN ps.b_ship_excess > k.label_k THEN 1 ELSE 0 END)  AS n_positive,
       ROUND(100.0 * AVG(CASE WHEN ps.b_ship_excess > k.label_k THEN 1 ELSE 0 END), 2) AS positive_pct
FROM v_s4_pair_seller ps
CROSS JOIN (SELECT column1 AS label_k FROM (VALUES (0), (1), (2), (3))) k
WHERE ps.pair = 'S3a' AND ps.is_evaluated = 1
GROUP BY k.label_k
ORDER BY k.label_k;


-- [DEC4-10] 보정 쌍(S3a) 규칙 후보 x 기준값별 정밀도·재현율
-- 규칙 후보 (입력은 모두 앞 기간 지표)
--   R1 ship_rate   : 앞 기간 출고 지연률 >= 기준값
--   R2 ship_excess : 앞 기간 출고 지연 초과 건수 >= 기준값 (주문량 보정)
--   R3 any_of_3    : 출고 지연률·취소율·저평점률 중 하나라도 각자의 기준값 이상
-- 기준값 = 앞 기간 10건 이상 셀러(is_front_eligible) 중 상위 q% 경계값 (q = 5, 10, 20, 30)
--   → 기준값을 정하는 데 뒤 기간 정보를 전혀 쓰지 않는다.
--   ROW_NUMBER로 큰 값부터 번호를 매기고, 번호 <= ceil(n * q / 100) 인 값 중 최솟값 = 경계값.
--   ceil은 정수 연산 (n*q + 99) / 100 으로 구한다.
--   동점은 모두 포함(>=). 경계값이 0이면 모두 걸리므로 값 > 0 조건을 같이 둔다.
-- 평가 = is_evaluated 셀러. 정밀도 = 맞힌 수 / 걸린 수, 재현율 = 맞힌 수 / 양성 수.
-- 라벨 k = 0~3 을 모두 계산 (k는 결정 전).
-- n_flagged_sp: 3단계 가설(SP 셀러가 과하게 걸리는지) 확인용.
-- (조건식) 은 SQLite에서 참이면 1, 거짓이면 0 이므로 SUM(조건식) = 건수.
-- @output: dec4_calib_rule_grid
WITH ps AS (
    SELECT * FROM v_s4_pair_seller WHERE pair = 'S3a'
),
scores AS (
    SELECT seller_id, 'ship_rate' AS metric, f_ship_rate AS val FROM ps WHERE is_front_eligible = 1 AND f_ship_rate   IS NOT NULL
    UNION ALL
    SELECT seller_id, 'ship_excess', f_ship_excess FROM ps WHERE is_front_eligible = 1 AND f_ship_excess IS NOT NULL
    UNION ALL
    SELECT seller_id, 'cancel_rate', f_cancel_rate FROM ps WHERE is_front_eligible = 1 AND f_cancel_rate IS NOT NULL
    UNION ALL
    SELECT seller_id, 'low_rate',    f_low_rate    FROM ps WHERE is_front_eligible = 1 AND f_low_rate    IS NOT NULL
),
ranked AS (
    SELECT metric, val,
           ROW_NUMBER() OVER (PARTITION BY metric ORDER BY val DESC) AS rn,
           COUNT(*)     OVER (PARTITION BY metric)                   AS n
    FROM scores
),
qs AS (SELECT column1 AS q FROM (VALUES (5), (10), (20), (30))),
thr AS (
    SELECT r.metric, qs.q, MIN(r.val) AS threshold
    FROM ranked r
    JOIN qs ON r.rn <= (r.n * qs.q + 99) / 100
    GROUP BY r.metric, qs.q
),
t AS (   -- 기준값을 q마다 한 행으로 펼친다
    SELECT q,
           MAX(CASE WHEN metric = 'ship_rate'   THEN threshold END) AS t_ship_rate,
           MAX(CASE WHEN metric = 'ship_excess' THEN threshold END) AS t_ship_excess,
           MAX(CASE WHEN metric = 'cancel_rate' THEN threshold END) AS t_cancel,
           MAX(CASE WHEN metric = 'low_rate'    THEN threshold END) AS t_low
    FROM thr GROUP BY q
),
flags AS (
    SELECT t.q, ps.seller_state, ps.b_ship_excess, 'R1 ship_rate' AS rule,
           CASE WHEN ps.f_ship_rate >= t.t_ship_rate AND ps.f_ship_rate > 0 THEN 1 ELSE 0 END AS flagged
    FROM ps CROSS JOIN t WHERE ps.is_evaluated = 1
    UNION ALL
    SELECT t.q, ps.seller_state, ps.b_ship_excess, 'R2 ship_excess',
           CASE WHEN ps.f_ship_excess >= t.t_ship_excess AND ps.f_ship_excess > 0 THEN 1 ELSE 0 END
    FROM ps CROSS JOIN t WHERE ps.is_evaluated = 1
    UNION ALL
    SELECT t.q, ps.seller_state, ps.b_ship_excess, 'R3 any_of_3',
           CASE WHEN (ps.f_ship_rate   >= t.t_ship_rate AND ps.f_ship_rate   > 0)
                  OR (ps.f_cancel_rate >= t.t_cancel    AND ps.f_cancel_rate > 0)
                  OR (ps.f_low_rate    >= t.t_low       AND ps.f_low_rate    > 0)
                THEN 1 ELSE 0 END
    FROM ps CROSS JOIN t WHERE ps.is_evaluated = 1
),
k AS (SELECT column1 AS label_k FROM (VALUES (0), (1), (2), (3)))
SELECT f.rule,
       f.q                                                AS top_q_pct,
       k.label_k,
       COUNT(*)                                           AS n_evaluated,
       SUM(f.b_ship_excess > k.label_k)                   AS n_positive,
       SUM(f.flagged)                                     AS n_flagged,
       SUM(f.flagged * (f.b_ship_excess > k.label_k))     AS n_tp,
       ROUND(100.0 * SUM(f.flagged * (f.b_ship_excess > k.label_k)) / NULLIF(SUM(f.flagged), 0), 2) AS precision_pct,
       ROUND(100.0 * SUM(f.flagged * (f.b_ship_excess > k.label_k)) / NULLIF(SUM(f.b_ship_excess > k.label_k), 0), 2) AS recall_pct,
       ROUND(100.0 * AVG(f.b_ship_excess > k.label_k), 2) AS base_rate_pct,
       SUM(f.flagged * (f.seller_state = 'SP'))           AS n_flagged_sp,
       SUM(f.seller_state = 'SP')                         AS n_evaluated_sp
FROM flags f
CROSS JOIN k
GROUP BY f.rule, f.q, k.label_k
ORDER BY k.label_k, f.rule, f.q;


-- [DEC4-11] 보정 쌍(S3a) 지표별 기준값 (DEC4-10에서 쓴 경계값을 사람이 읽을 수 있게)
-- 비율은 0~100(%), 초과 건수는 건 단위.
-- @output: dec4_calib_thresholds
WITH ps AS (SELECT * FROM v_s4_pair_seller WHERE pair = 'S3a' AND is_front_eligible = 1),
scores AS (
    SELECT 'ship_rate' AS metric, f_ship_rate AS val FROM ps WHERE f_ship_rate IS NOT NULL
    UNION ALL SELECT 'ship_excess', f_ship_excess FROM ps WHERE f_ship_excess IS NOT NULL
    UNION ALL SELECT 'cancel_rate', f_cancel_rate FROM ps WHERE f_cancel_rate IS NOT NULL
    UNION ALL SELECT 'low_rate',    f_low_rate    FROM ps WHERE f_low_rate    IS NOT NULL
),
ranked AS (
    SELECT metric, val,
           ROW_NUMBER() OVER (PARTITION BY metric ORDER BY val DESC) AS rn,
           COUNT(*)     OVER (PARTITION BY metric)                   AS n
    FROM scores
),
qs AS (SELECT column1 AS q FROM (VALUES (5), (10), (20), (30)))
SELECT r.metric,
       qs.q        AS top_q_pct,
       MAX(r.n)    AS n_front_eligible,
       ROUND(MIN(r.val) * CASE WHEN r.metric = 'ship_excess' THEN 1 ELSE 100 END, 2) AS threshold,
       SUM(r.val > 0) AS n_in_top_with_value_gt0
FROM ranked r
JOIN qs ON r.rn <= (r.n * qs.q + 99) / 100
GROUP BY r.metric, qs.q
ORDER BY r.metric, qs.q;



-- =====================================================================
-- Part 5. 시험 쌍(S3b) 평가 — 한 번만 실행 (결정 6~8, 2026-11-24)
-- ---------------------------------------------------------------------
-- 고정된 규칙: R2 = 앞 기간 출고 지연 초과 건수 >= 기준값 AND > 0
-- 고정된 기준값: S3a 앞 기간 10건+ 셀러의 상위 q% 경계값 (메인 q = 20)
--   → 기준값은 S3a에서만 계산하고, S3b에는 그 '값'을 그대로 적용한다.
--     (S3b에서 백분위를 다시 구하지 않는다.)
-- 라벨: 뒤 기간 출고 지연 초과 건수 > k (메인 k = 2)
-- 메인 결과 = (q=20, k=2). 나머지 q·k 조합은 '사전 선택 후 보조 보고'이며 선택에 쓰지 않았다.
-- s4_*.csv 는 7단계 대시보드용 (집계값만, 셀러 ID 없음)
-- =====================================================================


-- [V4-5a] 메인 조합 (q, k) — 한 곳에서만 정의한다 (2026-11-25 리뷰 반영)
-- 메인 q = 20, 메인 k = 2 (4단계 결정 7·8). S4-1~S4-5, 06의 V5-2가 모두 이 뷰를 읽는다.
DROP VIEW IF EXISTS v_s4_main_setting;
CREATE VIEW v_s4_main_setting AS
SELECT 20 AS main_q, 2 AS main_k;


-- [V4-5b] R2 기준값 (1행 = q 1개) — S3a 앞 기간 분포에서만 구한다 (DEC4-10과 같은 방법)
-- V4-5, S4-5, 06의 V5-2가 같은 계산을 각자 복사해 쓰던 것을 이 뷰 하나로 모았다.
-- 앞 기간 10건+ 셀러를 초과 건수 큰 순으로 세우고, 번호 <= ceil(n * q / 100) 인 값 중 최솟값 = 경계값.
DROP VIEW IF EXISTS v_s4_r2_thresholds;
CREATE VIEW v_s4_r2_thresholds AS
WITH ranked AS (
    SELECT f_ship_excess AS val,
           ROW_NUMBER() OVER (ORDER BY f_ship_excess DESC) AS rn,
           COUNT(*)     OVER ()                            AS n
    FROM v_s4_pair_seller
    WHERE pair = 'S3a' AND is_front_eligible = 1 AND f_ship_excess IS NOT NULL
),
qs AS (SELECT column1 AS q FROM (VALUES (5), (10), (20), (30)))
SELECT qs.q, MIN(r.val) AS threshold
FROM ranked r
JOIN qs ON r.rn <= (r.n * qs.q + 99) / 100
GROUP BY qs.q;


-- [V4-5] R2 규칙 평가표 (1행 = 쌍 x q x k)
-- thr: S3a에서 구한 경계값 (V4-5b).
-- ev : 두 쌍의 평가 대상 셀러에 같은 경계값을 적용해 걸림/양성을 표시.
-- 혼동행렬: TP 걸림+양성, FP 걸림+음성, FN 안 걸림+양성, TN 안 걸림+음성
-- lift = 정밀도 / 양성 비율 (무작위로 같은 수를 걸었을 때 대비 몇 배)
DROP VIEW IF EXISTS v_s4_r2_eval;
CREATE VIEW v_s4_r2_eval AS
WITH ps AS (
    SELECT * FROM v_s4_pair_seller
),
thr AS (
    SELECT q, threshold FROM v_s4_r2_thresholds
),
k AS (SELECT column1 AS label_k FROM (VALUES (0), (1), (2), (3))),
ev AS (
    SELECT ps.pair, thr.q, thr.threshold, k.label_k, ps.seller_state,
           CASE WHEN ps.f_ship_excess >= thr.threshold AND ps.f_ship_excess > 0 THEN 1 ELSE 0 END AS flagged,
           CASE WHEN ps.b_ship_excess > k.label_k THEN 1 ELSE 0 END                               AS positive
    FROM ps
    CROSS JOIN thr
    CROSS JOIN k
    WHERE ps.is_evaluated = 1
),
agg AS (
    SELECT pair, q, threshold, label_k,
           COUNT(*)                                   AS n_evaluated,
           SUM(positive)                              AS n_positive,
           SUM(flagged)                               AS n_flagged,
           SUM(flagged * positive)                    AS n_tp,
           SUM(flagged * (1 - positive))              AS n_fp,
           SUM((1 - flagged) * positive)              AS n_fn,
           SUM((1 - flagged) * (1 - positive))        AS n_tn,
           SUM(flagged * (seller_state = 'SP'))       AS n_flagged_sp,
           SUM(seller_state = 'SP')                   AS n_evaluated_sp
    FROM ev
    GROUP BY pair, q, threshold, label_k
)
SELECT pair,
       CASE WHEN q = (SELECT main_q FROM v_s4_main_setting)
             AND label_k = (SELECT main_k FROM v_s4_main_setting) THEN 'main (pre-selected)'
            ELSE 'supplementary (reported after selection)' END            AS result_role,
       q                                                                  AS top_q_pct,
       ROUND(threshold, 2)                                                AS threshold_excess,
       label_k,
       n_evaluated, n_positive, n_flagged, n_tp, n_fp, n_fn, n_tn,
       ROUND(100.0 * n_tp / NULLIF(n_flagged, 0), 2)                      AS precision_pct,
       ROUND(100.0 * n_tp / NULLIF(n_positive, 0), 2)                     AS recall_pct,
       ROUND(100.0 * n_positive / n_evaluated, 2)                         AS base_rate_pct,
       ROUND((1.0 * n_tp / NULLIF(n_flagged, 0)) / (1.0 * n_positive / n_evaluated), 2) AS lift,
       n_flagged_sp,
       ROUND(100.0 * n_flagged_sp / NULLIF(n_flagged, 0), 2)              AS flagged_sp_pct,
       ROUND(100.0 * n_evaluated_sp / n_evaluated, 2)                     AS evaluated_sp_pct
FROM agg;


-- [S4-1] 메인 결과: 시험 쌍 S3b, R2, q=20, k=2
-- @output: s4_backtest_main
SELECT e.*
FROM v_s4_r2_eval e
JOIN v_s4_main_setting m ON e.top_q_pct = m.main_q AND e.label_k = m.main_k
WHERE e.pair = 'S3b';


-- [S4-2] 보조 보고 (사전 선택 후): 시험 쌍 S3b, 같은 R2 규칙의 다른 q (k=2) 와 다른 k (q=20)
-- 선택에 쓰지 않았음을 result_role 컬럼으로 명시한다.
-- @output: s4_backtest_supplementary
SELECT e.*
FROM v_s4_r2_eval e
CROSS JOIN v_s4_main_setting m
WHERE e.pair = 'S3b'
  AND ((e.label_k = m.main_k AND e.top_q_pct <> m.main_q) OR (e.top_q_pct = m.main_q AND e.label_k <> m.main_k))
ORDER BY e.label_k, e.top_q_pct;


-- [S4-3] 보정 쌍 대비 시험 쌍: 같은 (q, k) 조합의 성능 변화
-- 시험 − 보정 차이(%p)와 lift 변화를 본다. 시험 쌍에서 크게 떨어지면 보정 쌍에 과적합된 것.
-- @output: s4_calib_vs_test
SELECT c.top_q_pct, c.label_k, c.result_role,
       c.n_evaluated   AS calib_n_evaluated, t.n_evaluated   AS test_n_evaluated,
       c.n_flagged     AS calib_n_flagged,   t.n_flagged     AS test_n_flagged,
       c.precision_pct AS calib_precision_pct, t.precision_pct AS test_precision_pct,
       ROUND(t.precision_pct - c.precision_pct, 2) AS precision_diff_pp,
       c.recall_pct    AS calib_recall_pct,  t.recall_pct    AS test_recall_pct,
       ROUND(t.recall_pct - c.recall_pct, 2)       AS recall_diff_pp,
       c.base_rate_pct AS calib_base_rate_pct, t.base_rate_pct AS test_base_rate_pct,
       c.lift          AS calib_lift,        t.lift          AS test_lift
FROM v_s4_r2_eval c
JOIN v_s4_r2_eval t
  ON t.top_q_pct = c.top_q_pct AND t.label_k = c.label_k AND t.pair = 'S3b'
CROSS JOIN v_s4_main_setting m
WHERE c.pair = 'S3a'
  AND ((c.label_k = m.main_k) OR (c.top_q_pct = m.main_q))
ORDER BY (c.result_role LIKE 'main%') DESC, c.label_k, c.top_q_pct;


-- [S4-4] 검증: 혼동행렬 4칸의 합 = 평가 대상 수 (모든 쌍 x q x k)
-- 보정 쌍(S3a) 값이 DEC4-10(dec4_calib_rule_grid)의 R2 행과 같은지는 두 CSV를 대조해 확인한다.
-- @output: s4_check_eval
SELECT pair, top_q_pct, label_k, n_evaluated,
       n_tp + n_fp + n_fn + n_tn AS confusion_sum,
       CASE WHEN n_tp + n_fp + n_fn + n_tn = n_evaluated THEN 'OK' ELSE 'CHECK' END AS status
FROM v_s4_r2_eval
ORDER BY pair, label_k, top_q_pct;



-- =====================================================================
-- Part 6. 사후 진단: SP 쏠림 공정성 점검 (2026-11-24, 규칙·기준값 변경 없음)
-- ---------------------------------------------------------------------
-- 메인 규칙(R2, S3a 경계값 q=20 고정, 라벨 k=2)의 S3b 결과를 SP / 비SP로 나눠 본다.
-- 목적은 진단뿐이다. 이 결과로 규칙이나 기준값을 바꾸지 않는다.
-- 질문: 걸린 셀러의 SP 비율(78.79%)이 평가 대상 SP 비율(67.36%)보다 높은 것은
--   (가) SP 셀러가 실제로 뒤 기간에 더 많이 나빠졌기 때문인가 (양성 비율 차이)
--   (나) 규칙이 SP에 불리하게 작동하기 때문인가 (같은 결과인데 SP가 더 많이 걸림 = 오탐률 차이)
-- 오탐률(FPR) = FP / (FP + TN): 실제로 나빠지지 않은 셀러 중 걸린 비율.
--   두 그룹의 FPR·재현율이 비슷하면 규칙은 그룹에 상관없이 비슷하게 작동하는 것이다.
-- 출고 지연률(앞·뒤 기간, 주문 합산)도 같이 붙여 실제 행동 차이를 본다.
-- =====================================================================


-- [S4-5] SP vs 비SP 그룹별 진단 (메인 조합만)
-- @output: s4_fairness_sp
WITH thr AS (   -- 메인 q의 S3a 경계값 (V4-5b, 고정값)과 메인 k
    SELECT t.threshold, m.main_k
    FROM v_s4_r2_thresholds t
    JOIN v_s4_main_setting m ON t.q = m.main_q
),
ev AS (
    SELECT CASE WHEN ps.seller_state = 'SP' THEN 'SP' ELSE 'non-SP' END AS seller_group,
           ps.f_ship_n, ps.f_ship_late, ps.b_ship_n, ps.b_ship_late,
           CASE WHEN ps.f_ship_excess >= thr.threshold AND ps.f_ship_excess > 0 THEN 1 ELSE 0 END AS flagged,
           CASE WHEN ps.b_ship_excess > thr.main_k THEN 1 ELSE 0 END                              AS positive
    FROM v_s4_pair_seller ps
    CROSS JOIN thr
    WHERE ps.pair = 'S3b' AND ps.is_evaluated = 1
),
grp AS (   -- 그룹별 + 전체(all) 행. ev 에도 seller_group 이 있어 묶는 열은 grp 로 이름을 따로 붙인다
    SELECT seller_group AS grp, * FROM ev
    UNION ALL
    SELECT 'all', * FROM ev
),
agg AS (
    SELECT grp AS seller_group,
           COUNT(*)                            AS n_evaluated,
           SUM(positive)                       AS n_positive,
           SUM(flagged)                        AS n_flagged,
           SUM(flagged * positive)             AS n_tp,
           SUM(flagged * (1 - positive))       AS n_fp,
           SUM((1 - flagged) * positive)       AS n_fn,
           SUM((1 - flagged) * (1 - positive)) AS n_tn,
           SUM(f_ship_late) AS f_late, SUM(f_ship_n) AS f_n,
           SUM(b_ship_late) AS b_late, SUM(b_ship_n) AS b_n
    FROM grp
    GROUP BY grp
),
tot AS (SELECT n_evaluated AS t_eval, n_positive AS t_pos, n_flagged AS t_flag FROM agg WHERE seller_group = 'all')
SELECT a.seller_group,
       a.n_evaluated, a.n_positive, a.n_flagged, a.n_tp, a.n_fp, a.n_fn, a.n_tn,
       ROUND(100.0 * a.n_positive / a.n_evaluated, 2)              AS base_rate_pct,
       ROUND(100.0 * a.n_flagged  / a.n_evaluated, 2)              AS flagged_rate_pct,
       ROUND(100.0 * a.n_tp / NULLIF(a.n_flagged, 0), 2)           AS precision_pct,
       ROUND(100.0 * a.n_tp / NULLIF(a.n_positive, 0), 2)          AS recall_pct,
       ROUND(100.0 * a.n_fp / NULLIF(a.n_fp + a.n_tn, 0), 2)       AS false_positive_rate_pct,
       ROUND(100.0 * a.n_evaluated / t.t_eval, 2)                  AS share_of_evaluated_pct,
       ROUND(100.0 * a.n_positive  / t.t_pos, 2)                   AS share_of_positive_pct,
       ROUND(100.0 * a.n_flagged   / t.t_flag, 2)                  AS share_of_flagged_pct,
       ROUND(100.0 * a.f_late / a.f_n, 2)                          AS front_ship_late_pct,
       ROUND(100.0 * a.b_late / a.b_n, 2)                          AS back_ship_late_pct
FROM agg a CROSS JOIN tot t
ORDER BY CASE a.seller_group WHEN 'SP' THEN 1 WHEN 'non-SP' THEN 2 ELSE 3 END;
