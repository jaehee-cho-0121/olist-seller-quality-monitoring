-- =====================================================================
-- 06_monthly_kpis.sql : 5단계 - 월별 KPI (대시보드용)
-- ---------------------------------------------------------------------
-- 월 기준: 구매월(purchase_month). '그 달에 들어온 주문이 결국 어떻게 됐나'를 본다.
--   → 예: 2017-11 구매 주문이 12월에 늦게 도착해도 2017-11 행의 지연으로 잡힌다.
-- 기간: 2017-01 ~ 2018-08 (1단계 결정 8)
--
-- 지표와 출처 뷰 (정의는 앞 단계 결정을 그대로 씀, 새 정의 없음)
--   주문 수, 고객 수령 기준 지연률, 취소율, 평균 점수, 1~2점 비율
--       : v_orders_clean   (플랫폼 전체 주문. 셀러 여러 명·품목 없는 주문 포함. 1단계 결정 1~8)
--   출고 지연률 (전체 / SP / 비SP)
--       : v_s4_seller_orders (셀러 1명 주문만. 4단계 결정 1·2의 판정 대상과 날짜 비교)
--         셀러 여러 명 주문은 출고 책임 셀러를 정할 수 없어 4단계와 같이 제외한다.
--   활성 셀러 수
--       : v_items_clean    (그 달 구매 주문에 품목이 1개 이상 있는 셀러. 상태 무관)
--
-- 비율 규칙: 플래그가 NULL(판정 대상 아님)이면 AVG/SUM 이 건너뛴다 (02 파일 머리말).
--   비율은 0~100, 소수 2자리. 전월 대비 변화는 LAG()로 구하고, 비율의 변화는 %p(_chg_pp).
--   변화는 '반올림된 비율'끼리 뺀다 → 대시보드에 보이는 두 숫자의 차이와 정확히 일치.
--
-- 출력 (모두 집계값만)
--   s5_monthly_kpis            : 1행 = 구매월 1개 (20행)
--   s5_monthly_ship_late_by_sp : 1행 = 구매월 × 셀러 그룹(SP / non-SP / all) (60행, 긴 형태)
--   s5_period_summary          : 1행 = 이상 구간 1개 + 나머지 달 (기간 합산 비율)
--   s5_check_totals            : 월별 합계 = 뷰 전체 합계 검증
--   (Part 2 진단) s5_bf_diag_groups / s5_bf_diag_outcomes / s5_bf_diag_check
--                : 2017-11을 앞 기간에서 뺐을 때 4단계 걸림·오탐이 어떻게 바뀌나 (규칙 변경 없음)
--
-- 실행 순서: 02_clean_views.sql → 05_seller_risk.sql (v_s4_seller_orders) 이 DB에 있어야 함
--         → python scripts/run_sql.py sql/06_monthly_kpis.sql
-- =====================================================================


-- [V5-1] 월별 KPI 원재료 (1행 = 구매월 1개)
-- 세 출처를 각각 월별로 먼저 집계한 뒤 월로 붙인다.
--   (주문 단위 뷰와 품목 단위 뷰를 먼저 JOIN하면 품목 수만큼 주문이 불어나므로)
-- period_tag: 사용자가 지정한 이상 구간 표시 (대시보드 주석용). 그 외 달은 'normal'.
DROP VIEW IF EXISTS v_s5_monthly;
CREATE VIEW v_s5_monthly AS
WITH plat AS (
    SELECT purchase_month,
           COUNT(*)            AS n_orders,
           SUM(delay_eligible) AS n_delay_eligible,
           SUM(is_late)        AS n_late,
           SUM(is_canceled)    AS n_canceled,
           COUNT(review_score) AS n_reviewed,
           SUM(review_score)   AS sum_score,
           SUM(is_low_score)   AS n_low_score
    FROM v_orders_clean
    GROUP BY purchase_month
),
ship AS (
    SELECT purchase_month,
           SUM(ship_eligible) AS n_ship_eligible,
           SUM(is_ship_late)  AS n_ship_late
    FROM v_s4_seller_orders
    GROUP BY purchase_month
),
act AS (
    SELECT purchase_month,
           COUNT(DISTINCT seller_id) AS n_active_sellers
    FROM v_items_clean
    GROUP BY purchase_month
)
SELECT p.*,
       s.n_ship_eligible,
       s.n_ship_late,
       a.n_active_sellers,
       CASE WHEN p.purchase_month IN ('2017-01', '2017-02') THEN 'early_2017'
            WHEN p.purchase_month = '2017-11'               THEN 'black_friday_2017'
            WHEN p.purchase_month IN ('2018-02', '2018-03') THEN 'delivery_disruption_2018'
            ELSE 'normal' END AS period_tag
FROM plat p
LEFT JOIN ship s ON s.purchase_month = p.purchase_month
LEFT JOIN act  a ON a.purchase_month = p.purchase_month;


-- [S5-1] 월별 KPI + 전월 대비 변화
-- LAG(x) OVER (ORDER BY purchase_month): 바로 앞 행(= 전월)의 값. 첫 달(2017-01)은 NULL.
-- 20개월이 빠짐없이 연속이라(1단계 dq7) '앞 행 = 전월'이 성립한다. → S5-CHK에서 개월 수 확인.
-- 1단계: rates CTE에서 비율을 반올림해 만들고, 2단계: 바깥 SELECT에서 LAG로 전월 값을 뺀다.
--   (윈도 함수 결과를 같은 SELECT 안에서 다시 계산에 쓸 수 없으므로 두 단계로 나눔)
-- @output: s5_monthly_kpis
WITH rates AS (
    SELECT purchase_month,
           period_tag,
           n_orders,
           n_delay_eligible,
           n_late,
           ROUND(100.0 * n_late / n_delay_eligible, 2)       AS late_pct,
           n_ship_eligible,
           n_ship_late,
           ROUND(100.0 * n_ship_late / n_ship_eligible, 2)   AS ship_late_pct,
           n_canceled,
           ROUND(100.0 * n_canceled / n_orders, 2)           AS canceled_pct,
           n_reviewed,
           ROUND(1.0 * sum_score / n_reviewed, 2)            AS avg_score,
           n_low_score,
           ROUND(100.0 * n_low_score / n_reviewed, 2)        AS low_score_pct,
           n_active_sellers
    FROM v_s5_monthly
)
SELECT r.*,
       r.n_orders - LAG(r.n_orders) OVER w                                        AS n_orders_chg,
       ROUND(100.0 * (r.n_orders - LAG(r.n_orders) OVER w) / LAG(r.n_orders) OVER w, 2)
                                                                                  AS n_orders_chg_pct,
       ROUND(r.late_pct      - LAG(r.late_pct)      OVER w, 2)                    AS late_pct_chg_pp,
       ROUND(r.ship_late_pct - LAG(r.ship_late_pct) OVER w, 2)                    AS ship_late_pct_chg_pp,
       ROUND(r.canceled_pct  - LAG(r.canceled_pct)  OVER w, 2)                    AS canceled_pct_chg_pp,
       ROUND(r.avg_score     - LAG(r.avg_score)     OVER w, 2)                    AS avg_score_chg,
       ROUND(r.low_score_pct - LAG(r.low_score_pct) OVER w, 2)                    AS low_score_pct_chg_pp,
       r.n_active_sellers - LAG(r.n_active_sellers) OVER w                        AS n_active_sellers_chg
FROM rates r
WINDOW w AS (ORDER BY r.purchase_month)
ORDER BY r.purchase_month;


-- [S5-2] 월별 출고 지연률: SP vs 비SP (긴 형태, 대시보드 선 그래프용)
-- 4단계 공정성 점검(s4_fairness_sp)과 같은 그룹: seller_state = 'SP' 이면 SP, 아니면 non-SP.
-- 'all' 행 = 두 그룹 합 → s5_monthly_kpis 의 ship_late_pct 와 같아야 한다 (S5-CHK).
-- UNION ALL로 그룹별 행과 전체 행을 쌓은 뒤, PARTITION BY seller_group 으로
--   그룹 안에서만 전월 값을 가져온다 (SP의 전월은 SP의 전월).
-- sp_gap_pp: 같은 달 SP − 비SP 차이(%p). 'all'·'non-SP' 행에는 NULL.
-- @output: s5_monthly_ship_late_by_sp
WITH g AS (
    SELECT purchase_month,
           CASE WHEN seller_state = 'SP' THEN 'SP' ELSE 'non-SP' END AS seller_group,
           COUNT(DISTINCT seller_id) AS n_active_sellers,
           SUM(ship_eligible)        AS n_ship_eligible,
           SUM(is_ship_late)         AS n_ship_late
    FROM v_s4_seller_orders
    GROUP BY purchase_month, seller_group
    UNION ALL
    SELECT purchase_month,
           'all',
           COUNT(DISTINCT seller_id),
           SUM(ship_eligible),
           SUM(is_ship_late)
    FROM v_s4_seller_orders
    GROUP BY purchase_month
),
r AS (
    SELECT g.*,
           ROUND(100.0 * n_ship_late / n_ship_eligible, 2) AS ship_late_pct
    FROM g
)
SELECT r.purchase_month,
       m.period_tag,
       r.seller_group,
       r.n_active_sellers,
       r.n_ship_eligible,
       r.n_ship_late,
       r.ship_late_pct,
       ROUND(r.ship_late_pct - LAG(r.ship_late_pct) OVER
             (PARTITION BY r.seller_group ORDER BY r.purchase_month), 2) AS ship_late_pct_chg_pp,
       CASE WHEN r.seller_group = 'SP'
            THEN ROUND(r.ship_late_pct - (SELECT n.ship_late_pct FROM r n
                                          WHERE n.purchase_month = r.purchase_month
                                            AND n.seller_group = 'non-SP'), 2)
       END AS sp_gap_pp
FROM r
JOIN v_s5_monthly m ON m.purchase_month = r.purchase_month
ORDER BY r.purchase_month,
         CASE r.seller_group WHEN 'SP' THEN 1 WHEN 'non-SP' THEN 2 ELSE 3 END;


-- [S5-3] 이상 구간 요약: 구간별로 건수를 합친 뒤 비율을 다시 계산
-- 왜: 월별 비율의 단순 평균은 주문이 적은 달(2017-01)을 과하게 반영한다.
--     건수 합 ÷ 분모 합(가중 평균)으로 구간끼리, 그리고 'normal' 달과 비교한다.
-- SP/비SP 출고 지연률도 같은 방식으로 구간별 합산.
-- @output: s5_period_summary
WITH sp AS (
    SELECT m.period_tag,
           SUM(CASE WHEN o.seller_state =  'SP' THEN o.ship_eligible END) AS n_sp_eligible,
           SUM(CASE WHEN o.seller_state =  'SP' THEN o.is_ship_late  END) AS n_sp_late,
           SUM(CASE WHEN o.seller_state <> 'SP' THEN o.ship_eligible END) AS n_nonsp_eligible,
           SUM(CASE WHEN o.seller_state <> 'SP' THEN o.is_ship_late  END) AS n_nonsp_late
    FROM v_s4_seller_orders o
    JOIN v_s5_monthly m ON m.purchase_month = o.purchase_month
    GROUP BY m.period_tag
)
SELECT m.period_tag,
       MIN(m.purchase_month)                                         AS first_month,
       MAX(m.purchase_month)                                         AS last_month,
       COUNT(*)                                                      AS n_months,
       SUM(m.n_orders)                                               AS n_orders,
       ROUND(100.0 * SUM(m.n_late)      / SUM(m.n_delay_eligible), 2) AS late_pct,
       ROUND(100.0 * SUM(m.n_ship_late) / SUM(m.n_ship_eligible), 2)  AS ship_late_pct,
       ROUND(100.0 * sp.n_sp_late    / sp.n_sp_eligible, 2)           AS sp_ship_late_pct,
       ROUND(100.0 * sp.n_nonsp_late / sp.n_nonsp_eligible, 2)        AS nonsp_ship_late_pct,
       ROUND(100.0 * SUM(m.n_canceled)  / SUM(m.n_orders), 2)         AS canceled_pct,
       ROUND(1.0   * SUM(m.sum_score)   / SUM(m.n_reviewed), 2)       AS avg_score,
       ROUND(100.0 * SUM(m.n_low_score) / SUM(m.n_reviewed), 2)       AS low_score_pct
FROM v_s5_monthly m
JOIN sp ON sp.period_tag = m.period_tag
GROUP BY m.period_tag
ORDER BY first_month;


-- [S5-CHK] 검증: 월별로 나눈 합계 = 뷰 전체에서 바로 센 값
-- 왜: GROUP BY·JOIN 과정에서 행이 빠지거나 불어나지 않았는지 두 길로 확인한다.
--     기대값은 앞 단계에서 이미 확인된 숫자와도 같아야 한다
--     (cv2: 주문 99,092 / 판정 대상 96,019 / 지연 6,529 / 리뷰 98,330 / 저평점 14,382).
-- @output: s5_check_totals
WITH chk AS (
    SELECT 'months in period (expect 20, consecutive)' AS check_name,
           (SELECT COUNT(*) FROM v_s5_monthly) AS actual,
           20 AS expected
    UNION ALL
    SELECT 'sum n_orders = v_orders_clean rows',
           (SELECT SUM(n_orders) FROM v_s5_monthly), (SELECT COUNT(*) FROM v_orders_clean)
    UNION ALL
    SELECT 'sum n_delay_eligible = v_orders_clean',
           (SELECT SUM(n_delay_eligible) FROM v_s5_monthly), (SELECT SUM(delay_eligible) FROM v_orders_clean)
    UNION ALL
    SELECT 'sum n_late = v_orders_clean',
           (SELECT SUM(n_late) FROM v_s5_monthly), (SELECT SUM(is_late) FROM v_orders_clean)
    UNION ALL
    SELECT 'sum n_canceled = v_orders_clean',
           (SELECT SUM(n_canceled) FROM v_s5_monthly), (SELECT SUM(is_canceled) FROM v_orders_clean)
    UNION ALL
    SELECT 'sum n_reviewed = v_orders_clean',
           (SELECT SUM(n_reviewed) FROM v_s5_monthly), (SELECT COUNT(review_score) FROM v_orders_clean)
    UNION ALL
    SELECT 'sum n_low_score = v_orders_clean',
           (SELECT SUM(n_low_score) FROM v_s5_monthly), (SELECT SUM(is_low_score) FROM v_orders_clean)
    UNION ALL
    SELECT 'sum n_ship_eligible = v_s4_seller_orders',
           (SELECT SUM(n_ship_eligible) FROM v_s5_monthly), (SELECT SUM(ship_eligible) FROM v_s4_seller_orders)
    UNION ALL
    SELECT 'sum n_ship_late = v_s4_seller_orders',
           (SELECT SUM(n_ship_late) FROM v_s5_monthly), (SELECT SUM(is_ship_late) FROM v_s4_seller_orders)
    UNION ALL
    -- SP + 비SP = 전체 (월마다 같아야 하므로, 다른 달 수를 센다 → 0이어야 함)
    SELECT 'months where SP + non-SP ship_late != all',
           (SELECT COUNT(*) FROM (
                SELECT purchase_month
                FROM v_s4_seller_orders
                GROUP BY purchase_month
                HAVING SUM(CASE WHEN seller_state =  'SP' THEN is_ship_late ELSE 0 END)
                     + SUM(CASE WHEN seller_state <> 'SP' THEN is_ship_late ELSE 0 END)
                    <> SUM(is_ship_late))),
           0
    UNION ALL
    -- 활성 셀러는 달마다 겹치므로 합이 아니라 '어느 달 값도 전체 셀러 수를 넘지 않음'만 확인
    SELECT 'months with active sellers > all sellers in period',
           (SELECT COUNT(*) FROM v_s5_monthly
            WHERE n_active_sellers > (SELECT COUNT(DISTINCT seller_id) FROM v_items_clean)),
           0
)
SELECT check_name,
       actual,
       expected,
       CASE WHEN actual = expected THEN 'OK' ELSE 'CHECK' END AS status
FROM chk;


-- =====================================================================
-- Part 2. 진단: 블랙프라이데이(2017-11)가 4단계 SP 오탐을 키웠나? (2026-11-24 결정 B)
-- ---------------------------------------------------------------------
-- 규칙·기준값은 바꾸지 않는다. 이 결과로 규칙을 고르거나 고치지 않는다 (진단만).
--   규칙 R2: 앞 기간 출고 지연 초과 건수 >= 1.04 (S3a에서 정한 값, 4단계와 같은 계산으로 다시 구함) 그리고 > 0
--   대상   : 4단계 S3b 평가 대상 셀러 337명 (v_s4_pair_seller, is_evaluated = 1). 라벨(양성)도 4단계 그대로.
-- 비교 두 버전 (앞 기간 입력만 다름)
--   with_nov    : 앞 기간 2017-07~11 (4단계 그대로)
--   without_nov : 앞 기간 2017-07~10. 셀러 지연·판정 대상과 플랫폼 평균 비율을 모두 07~10으로 다시 계산
-- 주의: 한 달을 빼면 판정 대상 주문이 줄어 초과 건수가 '기계적으로' 작아진다 (누구에게나).
--   → 그래서 한 그룹만 보지 않고 SP 오탐 / 비SP 오탐 / 정탐(TP)이 얼마나 다르게 줄어드는지 비교한다.
-- 보조 지표 nov_contrib: 4단계 앞 기간 플랫폼 비율(5.31%)을 그대로 두고 11월 주문만 떼어 낸 초과 기여분.
--   초과 건수 = 합계(월별 지연 - 월별 판정 대상 x 같은 플랫폼 비율) 이므로 월별로 나눠 더할 수 있다.
-- 출력은 집계값만 (셀러 ID 없음).
-- =====================================================================


-- [V5-2] 셀러별 진단표 (1행 = S3b 평가 대상 셀러 1명)
DROP VIEW IF EXISTS v_s5_bf_seller;
CREATE VIEW v_s5_bf_seller AS
WITH ranked AS (   -- S3a 상위 20% 경계값 (05의 V4-5, S4-5와 같은 계산 → 1.04)
    SELECT f_ship_excess AS val,
           ROW_NUMBER() OVER (ORDER BY f_ship_excess DESC) AS rn,
           COUNT(*)     OVER ()                            AS n
    FROM v_s4_pair_seller
    WHERE pair = 'S3a' AND is_front_eligible = 1 AND f_ship_excess IS NOT NULL
),
thr AS (
    SELECT MIN(val) AS threshold FROM ranked WHERE rn <= (n * 20 + 99) / 100
),
ev AS (            -- 4단계 메인 결과의 걸림, 양성 (그대로)
    SELECT ps.seller_id,
           CASE WHEN ps.seller_state = 'SP' THEN 'SP' ELSE 'non-SP' END AS seller_group,
           ps.f_ship_n, ps.f_ship_late, ps.f_ship_excess, ps.front_ship_rate,
           CASE WHEN ps.f_ship_excess >= thr.threshold AND ps.f_ship_excess > 0 THEN 1 ELSE 0 END AS flagged,
           CASE WHEN ps.b_ship_excess > 2 THEN 1 ELSE 0 END                                       AS positive,
           thr.threshold
    FROM v_s4_pair_seller ps
    CROSS JOIN thr
    WHERE ps.pair = 'S3b' AND ps.is_evaluated = 1
),
mon AS (           -- 셀러별 07~10 / 11월 출고 판정 대상, 지연
    SELECT seller_id,
           SUM(CASE WHEN purchase_month <  '2017-11' THEN ship_eligible END) AS n_0710,
           SUM(CASE WHEN purchase_month <  '2017-11' THEN is_ship_late  END) AS late_0710,
           SUM(CASE WHEN purchase_month =  '2017-11' THEN ship_eligible END) AS n_nov,
           SUM(CASE WHEN purchase_month =  '2017-11' THEN is_ship_late  END) AS late_nov
    FROM v_s4_seller_orders
    WHERE purchase_month BETWEEN '2017-07' AND '2017-11'
    GROUP BY seller_id
),
plat AS (          -- 07~10 플랫폼 평균 출고 지연률 (모든 셀러 1명 주문)
    SELECT AVG(is_ship_late) AS rate_0710
    FROM v_s4_seller_orders
    WHERE purchase_month BETWEEN '2017-07' AND '2017-10'
),
j AS (
    SELECT ev.*,
           COALESCE(m.n_0710, 0)    AS n_0710,
           COALESCE(m.late_0710, 0) AS late_0710,
           COALESCE(m.n_nov, 0)     AS n_nov,
           COALESCE(m.late_nov, 0)  AS late_nov,
           plat.rate_0710
    FROM ev
    LEFT JOIN mon m ON m.seller_id = ev.seller_id
    CROSS JOIN plat
)
SELECT j.*,
       CASE WHEN flagged = 1 AND positive = 1 THEN 'TP'
            WHEN flagged = 1 AND positive = 0 THEN 'FP'
            WHEN flagged = 0 AND positive = 1 THEN 'FN'
            ELSE 'TN' END                                        AS outcome,
       late_0710 - n_0710 * rate_0710                            AS excess_wo_nov,
       late_nov  - n_nov  * front_ship_rate                      AS nov_contrib,
       CASE WHEN late_0710 - n_0710 * rate_0710 >= threshold
             AND late_0710 - n_0710 * rate_0710 > 0 THEN 1 ELSE 0 END AS flagged_wo_nov
FROM j;


-- [S5-4] 그룹별 비교: 11월 포함 vs 제외 시 앞 기간 출고 지연률, 초과 건수, 걸린 셀러 수
-- 긴 형태: 1행 = 그룹(SP / non-SP / all) x 버전(with_nov / without_nov)
-- with_nov 행은 4단계 s4_fairness_sp 와 같아야 한다 (걸림 SP 52 / 비SP 14, 앞 출고 지연률 5.15 / 3.98).
-- nov_share_of_front_pct: 앞 기간 판정 대상 중 11월 주문 비중 (without_nov 행은 0)
-- @output: s5_bf_diag_groups
WITH g AS (
    SELECT seller_group AS grp, * FROM v_s5_bf_seller
    UNION ALL
    SELECT 'all', * FROM v_s5_bf_seller
),
v AS (
    SELECT grp, 'with_nov' AS version,
           COUNT(*)                                     AS n_sellers,
           SUM(f_ship_n)                                AS n_front_ship_eligible,
           SUM(f_ship_late)                             AS n_front_ship_late,
           ROUND(100.0 * MAX(front_ship_rate), 2)       AS platform_front_ship_late_pct,
           ROUND(SUM(f_ship_excess), 2)                 AS sum_front_excess,
           ROUND(AVG(f_ship_excess), 2)                 AS avg_front_excess,
           SUM(flagged)                                 AS n_flagged,
           SUM(flagged * positive)                      AS n_tp,
           SUM(flagged * (1 - positive))                AS n_fp,
           ROUND(100.0 * SUM(n_nov) / SUM(f_ship_n), 2) AS nov_share_of_front_pct
    FROM g GROUP BY grp
    UNION ALL
    SELECT grp, 'without_nov',
           COUNT(*),
           SUM(n_0710),
           SUM(late_0710),
           ROUND(100.0 * MAX(rate_0710), 2),
           ROUND(SUM(excess_wo_nov), 2),
           ROUND(AVG(excess_wo_nov), 2),
           SUM(flagged_wo_nov),
           SUM(flagged_wo_nov * positive),
           SUM(flagged_wo_nov * (1 - positive)),
           0.0
    FROM g GROUP BY grp
)
SELECT grp AS seller_group, version, n_sellers,
       n_front_ship_eligible, n_front_ship_late,
       ROUND(100.0 * n_front_ship_late / n_front_ship_eligible, 2) AS front_ship_late_pct,
       platform_front_ship_late_pct,
       sum_front_excess, avg_front_excess,
       n_flagged, n_tp, n_fp,
       nov_share_of_front_pct
FROM v
ORDER BY CASE grp WHEN 'SP' THEN 1 WHEN 'non-SP' THEN 2 ELSE 3 END, version DESC;


-- [S5-5] 4단계 결과 칸(TP/FP/FN/TN) x 그룹별: 11월을 빼도 여전히 걸리는 셀러 수
-- 핵심 질문: SP 오탐 28명, 비SP 오탐 6명 중 11월을 빼고 다시 계산해도 1.04 이상인 셀러는 몇 명?
--   SP 오탐의 stay_flagged_pct 가 정탐, 비SP 오탐보다 특히 낮고 avg_nov_contrib 가 크면 가설 지지.
-- n_newly_flagged: 원래 안 걸렸는데 11월을 빼면 걸리는 셀러 (FN, TN 칸).
-- @output: s5_bf_diag_outcomes
SELECT seller_group,
       outcome,
       COUNT(*)                                                   AS n_sellers,
       SUM(flagged)                                               AS n_flagged_with_nov,
       SUM(flagged_wo_nov * flagged)                              AS n_stay_flagged,
       SUM(flagged_wo_nov * (1 - flagged))                        AS n_newly_flagged,
       ROUND(100.0 * SUM(flagged_wo_nov * flagged) / NULLIF(SUM(flagged), 0), 2) AS stay_flagged_pct,
       ROUND(100.0 * SUM(n_nov) / SUM(f_ship_n), 2)               AS nov_share_of_front_pct,
       ROUND(100.0 * SUM(late_nov) / NULLIF(SUM(n_nov), 0), 2)    AS nov_ship_late_pct,
       ROUND(100.0 * SUM(late_0710) / NULLIF(SUM(n_0710), 0), 2)  AS jul_oct_ship_late_pct,
       ROUND(AVG(f_ship_excess), 2)                               AS avg_front_excess,
       ROUND(AVG(excess_wo_nov), 2)                               AS avg_excess_wo_nov,
       ROUND(AVG(nov_contrib), 2)                                 AS avg_nov_contrib
FROM v_s5_bf_seller
GROUP BY seller_group, outcome
ORDER BY CASE seller_group WHEN 'SP' THEN 1 ELSE 2 END,
         CASE outcome WHEN 'TP' THEN 1 WHEN 'FP' THEN 2 WHEN 'FN' THEN 3 ELSE 4 END;


-- [S5-CHK2] 진단 검증
-- 1) 대상 337명, 걸림 66 / TP 32 / FP 34 (s4_backtest_main 과 일치)
-- 2) 셀러마다 07~10 + 11월 = 4단계 앞 기간 판정 대상, 지연 (다른 셀러 수 → 0)
-- 3) 기준값이 1.04 (x100 반올림 = 104)
-- 4) 고정 비율 분해: 셀러마다 f_ship_excess = (07~10 기여) + nov_contrib (오차 1e-9 넘는 셀러 수 → 0)
-- @output: s5_bf_diag_check
WITH chk AS (
    SELECT 'evaluated sellers' AS check_name, (SELECT COUNT(*) FROM v_s5_bf_seller) AS actual, 337 AS expected
    UNION ALL SELECT 'flagged', (SELECT SUM(flagged) FROM v_s5_bf_seller), 66
    UNION ALL SELECT 'TP',      (SELECT COUNT(*) FROM v_s5_bf_seller WHERE outcome = 'TP'), 32
    UNION ALL SELECT 'FP',      (SELECT COUNT(*) FROM v_s5_bf_seller WHERE outcome = 'FP'), 34
    UNION ALL SELECT 'sellers where Jul-Oct + Nov != stage-4 front counts',
              (SELECT COUNT(*) FROM v_s5_bf_seller
               WHERE n_0710 + n_nov <> f_ship_n OR late_0710 + late_nov <> f_ship_late), 0
    UNION ALL SELECT 'threshold x100 (rounded)',
              (SELECT CAST(ROUND(MAX(threshold) * 100) AS INTEGER) FROM v_s5_bf_seller), 104
    UNION ALL SELECT 'sellers where excess != Jul-Oct part + nov_contrib (fixed rate)',
              (SELECT COUNT(*) FROM v_s5_bf_seller
               WHERE ABS(f_ship_excess - ((late_0710 - n_0710 * front_ship_rate) + nov_contrib)) > 1e-9), 0
)
SELECT check_name, actual, expected,
       CASE WHEN actual = expected THEN 'OK' ELSE 'CHECK' END AS status
FROM chk;
