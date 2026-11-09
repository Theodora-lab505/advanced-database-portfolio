-- =====================================================================
-- Portfolio 1: reference data (lookup tables, staff, internal GL accounts)
-- Run after 01_schema.sql
-- =====================================================================

INSERT INTO states (state_code, state_name) VALUES
    ('LA', 'Lagos'),
    ('FC', 'Federal Capital Territory'),
    ('OY', 'Oyo'),
    ('RI', 'Rivers'),
    ('KN', 'Kano'),
    ('EN', 'Enugu'),
    ('AN', 'Anambra'),
    ('KD', 'Kaduna');

-- Tier limits modelled on the CBN three-tiered KYC framework (illustrative values)
INSERT INTO kyc_tiers (kyc_tier, description, daily_transfer_limit, max_balance) VALUES
    (1, 'Tier 1: phone number + BVN, low limits',       50000.00,  300000.00),
    (2, 'Tier 2: ID document verified',                200000.00,  500000.00),
    (3, 'Tier 3: full KYC including address verified', 5000000.00, NULL);

-- '999' is the simulated KoboTrust code; the others are standard Nigerian bank codes
INSERT INTO banks (bank_code, bank_name) VALUES
    ('999', 'KoboTrust Digital (simulated)'),
    ('044', 'Access Bank'),
    ('058', 'Guaranty Trust Bank'),
    ('011', 'First Bank of Nigeria'),
    ('033', 'United Bank for Africa'),
    ('057', 'Zenith Bank');

INSERT INTO account_products (product_code, product_name, account_class, annual_interest_rate) VALUES
    ('WAL01', 'Kobo Wallet',             'WALLET',   0.00),
    ('SAV01', 'Kobo Target Savings',     'SAVINGS',  4.50),
    ('CUR01', 'Kobo Business Current',   'CURRENT',  0.00),
    ('GL',    'Internal General Ledger', 'INTERNAL', 0.00);

INSERT INTO staff (full_name, email, role) VALUES
    ('Chiamaka Obi',    'c.obi@kobotrust.example',    'SUPPORT'),
    ('Yusuf Abdullahi', 'y.abdullahi@kobotrust.example', 'OPERATIONS'),
    ('Kemi Lawal',      'k.lawal@kobotrust.example',  'COMPLIANCE');

-- Internal GL accounts (no customer owner)
INSERT INTO accounts (account_number, customer_id, product_code, opened_at) VALUES
    ('9000000001', NULL, 'GL', '2026-01-01'),   -- Cash / deposit settlement
    ('9000000002', NULL, 'GL', '2026-01-01');   -- NIP outward settlement (other banks)
