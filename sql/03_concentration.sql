-- =====================================================================
-- 03_concentration.sql : 2단계 - 문제(지연·취소·저평점)는 어디에 몰려 있나? (파레토)
-- ---------------------------------------------------------------------
-- 질문: 배송 지연, 취소, 저평점이 소수의 셀러/카테고리/지역(셀러 주)에 몰려 있는가?
--       몰려 있다면, 그건 그 셀러들이 '주문이 많아서'인가, '품질이 나빠서'인가?
--
-- 입력: 02_clean_views.sql 의 정제 뷰
--   - 셀러, 셀러 주(state): v_seller_orders  (셀러 1명 주문만. 결정 6)
--   - 카테고리:             v_items_clean    (셀러 여러 명 주문도 포함. 셀러 책임을 따지지 않으므로)
--
-- 문제 유형별 '분모(base)'
--   late       : 지연 판정 대상 주문 (delay_eligible = 1)
--   canceled   : 전체 주문
--   low_score  : 리뷰가 있는 주문 (review_score IS NOT NULL)
--
-- 출력(s2_*.csv)은 7단계 대시보드가 그대로 읽는다.
--   컬럼명 규칙: 건수 n_*, 비율 *_pct (0~100, 소수 둘째 자리), 집계값만.
--
-- 실행 순서: 02_clean_views.sql 을 먼저 실행해 정제 뷰가 있어야 한다.
--         → python scripts/run_sql.py sql/03_concentration.sql
-- =====================================================================


-- [V2-1] 셀러별 지표
-- 셀러 1명당 1행. 건수와 비율을 같이 둔다. (주문이 적은 셀러는 비율이 크게 흔들리므로)
-- SUM(is_late): is_late는 판정 대상이면 0/1, 아니면 NULL → SUM은 NULL을 건너뛴다.
-- COUNT(review_score): NULL이 아닌 값만 세므로 '리뷰 있는 주문 수'가 된다.
-- NULLIF(x, 0): 분모가 0이면 NULL로 바꿔 0으로 나누기 오류를 막는다. (결과 비율은 NULL)
DROP VIEW IF EXISTS v_s2_seller_metrics;
CREATE VIEW v_s2_seller_metrics AS
SELECT seller_id,
       seller_state,
       COUNT(*)            AS n_orders,
       SUM(delay_eligible) AS n_delay_eligible,
       SUM(is_late)        AS n_late,
       ROUND(100.0 * SUM(is_late) / NULLIF(SUM(delay_eligible), 0), 2) AS late_rate_pct,
       SUM(is_canceled)    AS n_canceled,
       ROUND(100.0 * SUM(is_canceled) / COUNT(*), 2)                    AS cancel_rate_pct,
       COUNT(review_score) AS n_reviewed,
       SUM(is_low_score)   AS n_low_score,
       ROUND(100.0 * SUM(is_low_score) / NULLIF(COUNT(review_score), 0), 2) AS low_score_rate_pct
FROM v_seller_orders
GROUP BY seller_id, seller_state;


-- [V2-1b] 공개용 셀러 번호 (7단계 결정 1, 2026-11-24)
-- 출력 CSV는 GitHub에 공개되므로 seller_id(해시)를 내보내지 않고 'Seller #번호'로 바꾼다.
-- 번호 = 주문 수 많은 순(같으면 seller_id 순)의 순번 → 매번 같은 셀러가 같은 번호를 받는다.
-- 셀러 지표(s2_seller_metrics)와 파레토 곡선(s2_pareto_curve)이 이 뷰 하나를 같이 써서 번호가 일치한다.
-- 분석용 뷰(v_s2_seller_metrics 등)는 seller_id를 그대로 둔다 (다른 단계가 조인에 씀).
DROP VIEW IF EXISTS v_s2_seller_labels;
CREATE VIEW v_s2_seller_labels AS
SELECT seller_id,
       'Seller #' || ROW_NUMBER() OVER (ORDER BY n_orders DESC, seller_id) AS seller_label
FROM v_s2_seller_metrics;


-- [V2-2] 셀러 주(state)별 지표
-- 셀러 지표와 같은 기준(v_seller_orders)이라 셀러 분석과 바로 비교할 수 있다.
DROP VIEW IF EXISTS v_s2_state_metrics;
CREATE VIEW v_s2_state_metrics AS
SELECT seller_state,
       COUNT(DISTINCT seller_id) AS n_sellers,
       COUNT(*)            AS n_orders,
       SUM(delay_eligible) AS n_delay_eligible,
       SUM(is_late)        AS n_late,
       ROUND(100.0 * SUM(is_late) / NULLIF(SUM(delay_eligible), 0), 2) AS late_rate_pct,
       SUM(is_canceled)    AS n_canceled,
       ROUND(100.0 * SUM(is_canceled) / COUNT(*), 2)                    AS cancel_rate_pct,
       COUNT(review_score) AS n_reviewed,
       SUM(is_low_score)   AS n_low_score,
       ROUND(100.0 * SUM(is_low_score) / NULLIF(COUNT(review_score), 0), 2) AS low_score_rate_pct
FROM v_seller_orders
GROUP BY seller_state;


-- [V2-3] 카테고리별 지표
-- v_items_clean 은 '품목' 단위라 한 주문이 여러 행일 수 있다.
--   → 주문 수는 COUNT(DISTINCT order_id) 로 센다.
--   → 조건부 주문 수는 COUNT(DISTINCT CASE WHEN 조건 THEN order_id END):
--      조건이 아니면 CASE가 NULL을 돌려주고, COUNT는 NULL을 세지 않는다.
-- 카테고리가 2~3개 섞인 주문(783건)은 각 카테고리에 한 번씩 들어간다.
DROP VIEW IF EXISTS v_s2_category_metrics;
CREATE VIEW v_s2_category_metrics AS
SELECT category,
       COUNT(DISTINCT order_id) AS n_orders,
       COUNT(DISTINCT CASE WHEN delay_eligible = 1 THEN order_id END) AS n_delay_eligible,
       COUNT(DISTINCT CASE WHEN is_late = 1        THEN order_id END) AS n_late,
       ROUND(100.0 * COUNT(DISTINCT CASE WHEN is_late = 1 THEN order_id END)
             / NULLIF(COUNT(DISTINCT CASE WHEN delay_eligible = 1 THEN order_id END), 0), 2) AS late_rate_pct,
       COUNT(DISTINCT CASE WHEN is_canceled = 1    THEN order_id END) AS n_canceled,
       ROUND(100.0 * COUNT(DISTINCT CASE WHEN is_canceled = 1 THEN order_id END)
             / COUNT(DISTINCT order_id), 2) AS cancel_rate_pct,
       COUNT(DISTINCT CASE WHEN is_low_score IS NOT NULL THEN order_id END) AS n_reviewed,
       COUNT(DISTINCT CASE WHEN is_low_score = 1   THEN order_id END) AS n_low_score,
       ROUND(100.0 * COUNT(DISTINCT CASE WHEN is_low_score = 1 THEN order_id END)
             / NULLIF(COUNT(DISTINCT CASE WHEN is_low_score IS NOT NULL THEN order_id END), 0), 2) AS low_score_rate_pct
FROM v_items_clean
GROUP BY category;


-- [V2-4] 파레토 곡선 (긴 형태: 차원 x 문제유형 x 대상)
-- 1) long: 세 지표 뷰를 '차원, 문제유형, 대상, 문제 건수, 분모' 다섯 칸으로 맞춰 쌓는다(UNION ALL).
-- 2) 문제 건수가 많은 순으로 줄을 세우고 누적 비율을 구한다.
--    SUM(...) OVER (PARTITION BY 차원, 문제유형 ORDER BY ... ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
--      = 같은 (차원, 문제유형) 안에서 첫 행부터 지금 행까지의 누적합.
--    ROWS 를 명시하는 이유: 기본값(RANGE)은 문제 건수가 같은 행들을 한꺼번에 더해 버려서
--      누적값이 계단처럼 튄다. ROWS는 한 행씩 더한다.
--    문제 건수가 같으면 분모(n_base)가 작은 쪽을 앞에 둔다 = 비율이 더 나쁜 쪽이 먼저.
--      (문제 0건인 대상이 많을 때, 이 순서가 없으면 상위 20%의 주문 비중이 임의로 정해진다)
--    그래도 같으면 entity 이름순으로 정해 결과가 매번 같게 한다.
-- 3) cum_base_pct: 같은 순서로 '분모(주문)'도 누적한다.
--    → "상위 20% 셀러가 지연의 X%를 차지하지만, 주문으로는 Y%" 처럼
--      문제 집중이 단지 주문량 때문인지 비교하는 데 쓴다.
-- 분모가 0인 셀러는 그 문제 유형에서 뺀다 (2026-11-25 리뷰 반영):
--   지연   = 지연 판정 대상 0건 셀러 130명, 저평점 = 리뷰 0건 셀러 5명.
--   이 셀러들은 문제 건수가 NULL('해당 없음')이라 '문제 0건'에도 '문제 있음'에도 안 세지는데
--   대상 수(n_entities)에만 들어가, 0건 비율 + 문제 있음 비율이 100%가 되지 않았다.
--   (취소는 분모가 주문 수라 0인 셀러가 없다)
DROP VIEW IF EXISTS v_s2_pareto_curve;
CREATE VIEW v_s2_pareto_curve AS
WITH long AS (
    SELECT 'seller' AS dimension, 'late' AS problem_type, seller_id AS entity,
           n_late AS n_problem, n_delay_eligible AS n_base FROM v_s2_seller_metrics
    WHERE n_delay_eligible > 0
    UNION ALL
    SELECT 'seller', 'canceled',  seller_id, n_canceled,  n_orders   FROM v_s2_seller_metrics
    UNION ALL
    SELECT 'seller', 'low_score', seller_id, n_low_score, n_reviewed FROM v_s2_seller_metrics
    WHERE n_reviewed > 0
    UNION ALL
    SELECT 'category', 'late',      category, n_late,      n_delay_eligible FROM v_s2_category_metrics
    UNION ALL
    SELECT 'category', 'canceled',  category, n_canceled,  n_orders         FROM v_s2_category_metrics
    UNION ALL
    SELECT 'category', 'low_score', category, n_low_score, n_reviewed       FROM v_s2_category_metrics
    UNION ALL
    SELECT 'seller_state', 'late',      seller_state, n_late,      n_delay_eligible FROM v_s2_state_metrics
    UNION ALL
    SELECT 'seller_state', 'canceled',  seller_state, n_canceled,  n_orders         FROM v_s2_state_metrics
    UNION ALL
    SELECT 'seller_state', 'low_score', seller_state, n_low_score, n_reviewed       FROM v_s2_state_metrics
),
running AS (
    SELECT dimension, problem_type, entity, n_problem, n_base,
           ROW_NUMBER() OVER w AS entity_rank,
           SUM(n_problem) OVER (w ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cum_problem,
           SUM(n_base)    OVER (w ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cum_base,
           SUM(n_problem) OVER (PARTITION BY dimension, problem_type) AS total_problem,
           SUM(n_base)    OVER (PARTITION BY dimension, problem_type) AS total_base,
           COUNT(*)       OVER (PARTITION BY dimension, problem_type) AS n_entities
    FROM long
    WINDOW w AS (PARTITION BY dimension, problem_type ORDER BY n_problem DESC, n_base ASC, entity)
)
SELECT dimension,
       problem_type,
       entity_rank,
       entity,
       n_problem,
       n_base,
       ROUND(100.0 * entity_rank / n_entities, 2)        AS cum_entity_pct,
       ROUND(100.0 * cum_problem / NULLIF(total_problem, 0), 2) AS cum_problem_pct,
       ROUND(100.0 * cum_base    / NULLIF(total_base, 0), 2)    AS cum_base_pct
FROM running;


-- =====================================================================
-- 출력 (대시보드용 s2_*.csv)
-- =====================================================================


-- [S2-1~3 공통] 초과 문제 건수 (excess_*) — 2단계 결정 2
-- 질문: "이 셀러는 주문이 많아서 문제가 많은가, 품질이 나빠서 많은가?"
--   기대 건수 = 분모 x 전체 평균 비율   (평균 수준의 셀러였다면 나왔을 문제 건수)
--   초과 건수 = 실제 건수 - 기대 건수   (+ 면 평균보다 나쁨, - 면 평균보다 좋음)
-- 전체 평균 비율 = SUM(문제) OVER () / SUM(분모) OVER ()
--   OVER () 는 '모든 행'을 하나의 창으로 보고 합계를 각 행 옆에 붙인다. (GROUP BY 없이 전체 합계)
--   1.0 * 을 곱하는 이유: 정수 / 정수는 SQLite에서 정수 나눗셈(소수점 버림)이 된다.
-- 같은 차원 안에서 초과 건수를 모두 더하면 0이 된다. (실제 합계 = 기대 합계) → [S2-8]에서 검증
-- 분모가 0인 셀러는 문제 건수(SUM)가 NULL이라 초과 건수도 NULL = '해당 없음' (비율과 같은 규칙)
--   지연 판정 대상 0건 셀러 130명, 리뷰 0건 셀러 5명.
-- 대시보드 비율 순위는 n_orders >= 20 셀러만 쓴다(결정 1). 초과 건수는 주문 수가 반영된 값이라 전체를 둔다.


-- [S2-1] 셀러별 지표 (대시보드: 셀러 표/필터)
-- seller_id 대신 공개용 번호(seller_label)를 내보낸다 ([V2-1b]). 나머지 컬럼·계산·정렬은 그대로.
-- JOIN 은 1:1 (셀러마다 번호 1개)이라 행 수가 바뀌지 않고, OVER () 합계도 그대로다.
-- @output: s2_seller_metrics
SELECT l.seller_label,
       m.seller_state, m.n_orders, m.n_delay_eligible, m.n_late, m.late_rate_pct,
       m.n_canceled, m.cancel_rate_pct, m.n_reviewed, m.n_low_score, m.low_score_rate_pct,
       ROUND(m.n_late      - m.n_delay_eligible * (1.0 * SUM(m.n_late)      OVER () / SUM(m.n_delay_eligible) OVER ()), 2) AS excess_late,
       ROUND(m.n_canceled  - m.n_orders         * (1.0 * SUM(m.n_canceled)  OVER () / SUM(m.n_orders)         OVER ()), 2) AS excess_canceled,
       ROUND(m.n_low_score - m.n_reviewed       * (1.0 * SUM(m.n_low_score) OVER () / SUM(m.n_reviewed)       OVER ()), 2) AS excess_low_score
FROM v_s2_seller_metrics m
JOIN v_s2_seller_labels l ON l.seller_id = m.seller_id
ORDER BY m.n_orders DESC, m.seller_id;


-- [S2-2] 셀러 주별 지표 (초과 건수 계산은 [S2-1]과 같음)
-- @output: s2_state_metrics
SELECT *,
       ROUND(n_late      - n_delay_eligible * (1.0 * SUM(n_late)      OVER () / SUM(n_delay_eligible) OVER ()), 2) AS excess_late,
       ROUND(n_canceled  - n_orders         * (1.0 * SUM(n_canceled)  OVER () / SUM(n_orders)         OVER ()), 2) AS excess_canceled,
       ROUND(n_low_score - n_reviewed       * (1.0 * SUM(n_low_score) OVER () / SUM(n_reviewed)       OVER ()), 2) AS excess_low_score
FROM v_s2_state_metrics
ORDER BY n_orders DESC;


-- [S2-3] 카테고리별 지표 (초과 건수 계산은 [S2-1]과 같음)
-- 평균 비율은 카테고리 합계로 구한다. 다카테고리 주문이 두 번 세지지만 분자·분모에 똑같이 들어가므로
-- 카테고리끼리 비교하는 기준으로는 일관된다.
-- @output: s2_category_metrics
SELECT *,
       ROUND(n_late      - n_delay_eligible * (1.0 * SUM(n_late)      OVER () / SUM(n_delay_eligible) OVER ()), 2) AS excess_late,
       ROUND(n_canceled  - n_orders         * (1.0 * SUM(n_canceled)  OVER () / SUM(n_orders)         OVER ()), 2) AS excess_canceled,
       ROUND(n_low_score - n_reviewed       * (1.0 * SUM(n_low_score) OVER () / SUM(n_reviewed)       OVER ()), 2) AS excess_low_score
FROM v_s2_category_metrics
ORDER BY n_orders DESC;


-- [S2-4] 파레토 곡선 (대시보드: 누적 그래프)
-- 셀러 행의 entity(seller_id)만 공개용 번호로 바꾼다 ([V2-1b]). 카테고리·주 행은 LEFT JOIN이 안 맞아 원래 이름 유지.
-- 순위(entity_rank)는 뷰 안에서 seller_id 기준으로 이미 정해졌으므로 바뀌지 않는다.
-- @output: s2_pareto_curve
SELECT p.dimension, p.problem_type, p.entity_rank,
       COALESCE(l.seller_label, p.entity) AS entity,
       p.n_problem, p.n_base, p.cum_entity_pct, p.cum_problem_pct, p.cum_base_pct
FROM v_s2_pareto_curve p
LEFT JOIN v_s2_seller_labels l ON p.dimension = 'seller' AND l.seller_id = p.entity
ORDER BY p.dimension, p.problem_type, p.entity_rank;


-- [S2-5] 집중도 요약: 차원 x 문제유형 마다 한 줄
-- top20_*        : 문제 건수 기준 상위 20% 대상이 차지하는 문제 비중 / 분모(주문) 비중
--                  → 문제 비중이 주문 비중보다 훨씬 크면 '주문이 많아서'가 아니라 '문제가 몰려서'
-- entities_for_80pct_problem_pct : 문제의 80%를 채우는 데 필요한 대상 비율 (작을수록 집중)
-- base_share_at_80pct_problem_pct : 그 대상들이 가진 주문(분모) 비중
-- pct_entities_zero_problem : 문제가 한 건도 없는 대상의 비율
--   (셀러 지연의 대상 = 지연 판정 대상 1건 이상 셀러, 셀러 저평점의 대상 = 리뷰 1건 이상 셀러. [V2-4] 참고)
-- 누적 비율은 계속 커지기만 하므로(단조 증가),
--   'cum_entity_pct <= 20 인 행 중 최대값' = 상위 20% 지점의 값,
--   'cum_problem_pct >= 80 인 행 중 최소값' = 80%에 처음 도달한 지점의 값.
-- @output: s2_concentration_summary
SELECT dimension,
       problem_type,
       COUNT(*)                                          AS n_entities,
       SUM(CASE WHEN n_problem > 0 THEN 1 ELSE 0 END)    AS n_entities_with_problem,
       SUM(n_problem)                                    AS n_problems,
       ROUND(100.0 * SUM(CASE WHEN n_problem = 0 THEN 1 ELSE 0 END) / COUNT(*), 2)
                                                         AS pct_entities_zero_problem,
       MAX(CASE WHEN cum_entity_pct <= 20 THEN cum_problem_pct END) AS top20_problem_share_pct,
       MAX(CASE WHEN cum_entity_pct <= 20 THEN cum_base_pct END)    AS top20_base_share_pct,
       MIN(CASE WHEN cum_problem_pct >= 80 THEN cum_entity_pct END) AS entities_for_80pct_problem_pct,
       MIN(CASE WHEN cum_problem_pct >= 80 THEN cum_base_pct END)   AS base_share_at_80pct_problem_pct
FROM v_s2_pareto_curve
GROUP BY dimension, problem_type
ORDER BY dimension, problem_type;


-- [S2-6] 셀러 규모(주문 수) 구간별 비율
-- 왜: 주문이 적은 셀러의 비율은 운에 크게 좌우된다. (주문 2건 중 1건 지연 = 50%)
--     구간별로 셀러 수, 주문 비중, 비율의 평균과 흩어짐을 보고
--     4단계 '최소 주문 수' 기준을 정하는 근거로 쓴다.
-- pooled_*_pct : 구간 안 주문을 모두 합쳐 계산한 비율 (구간 전체의 실제 비율)
-- pct_sellers_any_late : 지연이 1건이라도 있는 셀러 비율
-- pct_sellers_late_rate_ge_20 : 지연률 20% 이상인 셀러 비율 → 작은 셀러일수록 '극단값'이 많은지 확인
-- @output: s2_seller_size_bands
WITH banded AS (
    SELECT *,
           CASE WHEN n_orders < 5   THEN '1: 1-4'
                WHEN n_orders < 20  THEN '2: 5-19'
                WHEN n_orders < 50  THEN '3: 20-49'
                WHEN n_orders < 100 THEN '4: 50-99'
                ELSE                     '5: 100+' END AS size_band
    FROM v_s2_seller_metrics
)
SELECT size_band,
       COUNT(*)      AS n_sellers,
       SUM(n_orders) AS n_orders,
       ROUND(100.0 * SUM(n_orders) / SUM(SUM(n_orders)) OVER (), 2) AS order_share_pct,
       ROUND(100.0 * SUM(n_late) / SUM(n_delay_eligible), 2)        AS pooled_late_rate_pct,
       ROUND(100.0 * SUM(n_low_score) / SUM(n_reviewed), 2)         AS pooled_low_score_rate_pct,
       ROUND(100.0 * SUM(n_canceled) / SUM(n_orders), 2)            AS pooled_cancel_rate_pct,
       ROUND(100.0 * SUM(CASE WHEN n_late > 0 THEN 1 ELSE 0 END) / COUNT(*), 2) AS pct_sellers_any_late,
       ROUND(100.0 * SUM(CASE WHEN late_rate_pct >= 20 THEN 1 ELSE 0 END) / COUNT(*), 2)
                                                                    AS pct_sellers_late_rate_ge_20
FROM banded
GROUP BY size_band
ORDER BY size_band;


-- [S2-7] 검증: 지표 뷰의 합계가 정제 뷰의 합계와 같은가?
-- 왜: GROUP BY 과정에서 주문이 빠지거나 중복되지 않았는지 확인한다.
--     셀러·주 합계는 v_seller_orders 합계와 같아야 한다.
--     카테고리 합계는 다카테고리 주문 때문에 v_items_clean 의 고유 주문 수보다 '크거나 같아야' 한다.
-- @output: s2_check_totals
SELECT 'seller sum vs v_seller_orders' AS check_name,
       (SELECT SUM(n_orders) FROM v_s2_seller_metrics) AS actual,
       (SELECT COUNT(*) FROM v_seller_orders)          AS expected
UNION ALL
SELECT 'state sum vs v_seller_orders',
       (SELECT SUM(n_orders) FROM v_s2_state_metrics),
       (SELECT COUNT(*) FROM v_seller_orders)
UNION ALL
SELECT 'seller late sum vs v_seller_orders',
       (SELECT SUM(n_late) FROM v_s2_seller_metrics),
       (SELECT SUM(is_late) FROM v_seller_orders)
UNION ALL
SELECT 'category order sum (>= distinct orders)',
       (SELECT SUM(n_orders) FROM v_s2_category_metrics),
       (SELECT COUNT(DISTINCT order_id) FROM v_items_clean);


-- [S2-8] 검증: 초과 건수의 합은 차원마다 0인가?
-- 왜: 실제 합계 = 분모 합계 x (실제 합계 / 분모 합계) = 기대 합계 이므로, 초과 건수의 합은 0이어야 한다.
--     0에서 벗어나면 기대 건수 계산(정수 나눗셈, NULL 처리 등)이 틀린 것.
--     행마다 소수 둘째 자리로 반올림했으므로 합에는 아주 작은 오차가 남을 수 있다.
-- 초과 건수를 위 [S2-1~3]과 같은 식으로 다시 계산한 뒤 차원별로 더한다.
-- @output: s2_check_excess
WITH ex AS (
    SELECT 'seller' AS dimension,
           n_late      - n_delay_eligible * (1.0 * SUM(n_late)      OVER () / SUM(n_delay_eligible) OVER ()) AS excess_late,
           n_canceled  - n_orders         * (1.0 * SUM(n_canceled)  OVER () / SUM(n_orders)         OVER ()) AS excess_canceled,
           n_low_score - n_reviewed       * (1.0 * SUM(n_low_score) OVER () / SUM(n_reviewed)       OVER ()) AS excess_low_score
    FROM v_s2_seller_metrics
    UNION ALL
    SELECT 'seller_state',
           n_late      - n_delay_eligible * (1.0 * SUM(n_late)      OVER () / SUM(n_delay_eligible) OVER ()),
           n_canceled  - n_orders         * (1.0 * SUM(n_canceled)  OVER () / SUM(n_orders)         OVER ()),
           n_low_score - n_reviewed       * (1.0 * SUM(n_low_score) OVER () / SUM(n_reviewed)       OVER ())
    FROM v_s2_state_metrics
    UNION ALL
    SELECT 'category',
           n_late      - n_delay_eligible * (1.0 * SUM(n_late)      OVER () / SUM(n_delay_eligible) OVER ()),
           n_canceled  - n_orders         * (1.0 * SUM(n_canceled)  OVER () / SUM(n_orders)         OVER ()),
           n_low_score - n_reviewed       * (1.0 * SUM(n_low_score) OVER () / SUM(n_reviewed)       OVER ())
    FROM v_s2_category_metrics
)
SELECT dimension,
       COUNT(*)                         AS n_entities,
       ROUND(SUM(excess_late), 6)       AS sum_excess_late,
       ROUND(SUM(excess_canceled), 6)   AS sum_excess_canceled,
       ROUND(SUM(excess_low_score), 6)  AS sum_excess_low_score
FROM ex
GROUP BY dimension
ORDER BY dimension;
