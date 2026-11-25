-- =====================================================================
-- 00_schema.sql : Olist 원본 CSV를 담을 테이블 정의
-- ---------------------------------------------------------------------
-- 설계 원칙
-- 1) PRIMARY KEY / UNIQUE 제약을 일부러 걸지 않는다.
--    → 제약이 있으면 중복 행이 적재 단계에서 에러로 막혀 버려서,
--      01_data_quality.sql에서 "중복이 몇 건인지" 셀 수가 없기 때문.
-- 2) 날짜/시각은 TEXT로 저장한다. ('YYYY-MM-DD HH:MM:SS' 형식)
--    → SQLite에는 별도 날짜 타입이 없다. ISO 형식 문자열은
--      문자열 비교로도 시간 순서가 맞고, julianday()로 일수 계산이 가능하다.
-- 3) 컬럼명은 원본 CSV와 동일하게 둔다. (원본 오타 'lenght'도 그대로)
--    → 원본과 1:1로 대응해야 적재 스크립트가 단순해지고 추적이 쉽다.
-- =====================================================================

CREATE TABLE customers (
    customer_id              TEXT,   -- 주문마다 새로 발급되는 고객 ID
    customer_unique_id       TEXT,   -- 실제 고객(사람) 단위 ID
    customer_zip_code_prefix TEXT,   -- 앞자리 0 보존을 위해 TEXT
    customer_city            TEXT,
    customer_state           TEXT
);

CREATE TABLE geolocation (
    geolocation_zip_code_prefix TEXT,
    geolocation_lat             REAL,
    geolocation_lng             REAL,
    geolocation_city            TEXT,
    geolocation_state           TEXT
);

CREATE TABLE orders (
    order_id                      TEXT,
    customer_id                   TEXT,
    order_status                  TEXT,  -- delivered, shipped, canceled 등
    order_purchase_timestamp      TEXT,  -- 구매 시각
    order_approved_at             TEXT,  -- 결제 승인 시각
    order_delivered_carrier_date  TEXT,  -- 셀러 → 택배사 인계 시각
    order_delivered_customer_date TEXT,  -- 고객 수령 시각
    order_estimated_delivery_date TEXT   -- 고객에게 안내된 예상 도착일
);

CREATE TABLE order_items (
    order_id            TEXT,
    order_item_id       INTEGER,  -- 주문 내 품목 순번 (1, 2, 3 ...)
    product_id          TEXT,
    seller_id           TEXT,
    shipping_limit_date TEXT,     -- 셀러가 택배사에 넘겨야 하는 기한
    price               REAL,
    freight_value       REAL
);

CREATE TABLE order_payments (
    order_id             TEXT,
    payment_sequential   INTEGER,
    payment_type         TEXT,
    payment_installments INTEGER,
    payment_value        REAL
);

CREATE TABLE order_reviews (
    review_id               TEXT,
    order_id                TEXT,
    review_score            INTEGER,  -- 1~5점
    review_comment_title    TEXT,
    review_comment_message  TEXT,
    review_creation_date    TEXT,     -- 리뷰 요청(설문 발송) 일자
    review_answer_timestamp TEXT      -- 고객 응답 시각
);

CREATE TABLE products (
    product_id                 TEXT,
    product_category_name      TEXT,  -- 포르투갈어 카테고리명
    product_name_lenght        INTEGER,
    product_description_lenght INTEGER,
    product_photos_qty         INTEGER,
    product_weight_g           REAL,
    product_length_cm          REAL,
    product_height_cm          REAL,
    product_width_cm           REAL
);

CREATE TABLE sellers (
    seller_id              TEXT,
    seller_zip_code_prefix TEXT,
    seller_city            TEXT,
    seller_state           TEXT
);

CREATE TABLE category_translation (
    product_category_name         TEXT,
    product_category_name_english TEXT
);

-- 자주 JOIN하는 키에 인덱스를 만든다. (결과에는 영향 없고 속도만 빨라짐)
CREATE INDEX idx_items_order    ON order_items (order_id);
CREATE INDEX idx_items_seller   ON order_items (seller_id);
CREATE INDEX idx_reviews_order  ON order_reviews (order_id);
CREATE INDEX idx_orders_id      ON orders (order_id);
CREATE INDEX idx_products_id    ON products (product_id);
-- 아래 3개는 01_data_quality.sql [DQ8] NOT EXISTS 점검용.
-- 인덱스가 없으면 주문 1건마다 고객 테이블 전체를 훑어서(약 99k x 99k) 실행이 끝나지 않는다.
CREATE INDEX idx_customers_id   ON customers (customer_id);
CREATE INDEX idx_sellers_id     ON sellers (seller_id);
CREATE INDEX idx_cat_name       ON category_translation (product_category_name);
