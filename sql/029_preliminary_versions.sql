-- DNB sends each payment twice: for a day or so after booking in a
-- preliminary wording, "Giro  1234, Eksempel Forsikring As, Avtalegiro"
-- (two spaces and a number after the type word, no counterparty), then
-- final, under a new reference: "600000006 Giro, Eksempel Forsikring As,
-- Avtalegiro". The nightly sync stored both, so from November 2026 such
-- payments, loan instalments and wages counted twice. (The full history
-- download has only final versions.)
--
-- 1. txn.preliminary_ref: the reference of the preliminary version a row
--    took over, so that version is not stored again if the bank resends it.
--    heimkunnskap/db.py (_settle) now lets a final version replace its
--    preliminary row; banks/dnb.py tells the two wordings apart.
-- 2. Merge the pairs already stored: the final row stays, takes over the
--    preliminary row's hand marks and links, and remembers its reference;
--    the preliminary row goes. A pair is one account, booking date, amount,
--    type word and payee (the first field after the type), lower case,
--    matched one to one in id order. Must match banks/dnb.py.

ALTER TABLE txn ADD COLUMN preliminary_ref text;
CREATE UNIQUE INDEX txn_preliminary_ref_uq ON txn (account_id, preliminary_ref)
    WHERE preliminary_ref IS NOT NULL;

CREATE TEMP TABLE settled ON COMMIT DROP AS
WITH early AS (
    SELECT t.id, t.account_id, t.booking_date, t.amount_minor, t.external_ref,
           lower(substring(t.description FROM '^([^ ,0-9]+) {2,}[0-9]+, ')) AS type,
           lower(regexp_replace(btrim(substring(t.description FROM '^[^ ,0-9]+ {2,}[0-9]+, ([^,]*)')),
                                '\s+', ' ', 'g')) AS payee
    FROM txn t
    JOIN account a ON a.id = t.account_id
    WHERE a.aspsp_name = 'DNB'
      AND t.description ~ '^[^ ,0-9]+ {2,}[0-9]+, '
), final AS (
    SELECT t.id, t.account_id, t.booking_date, t.amount_minor,
           lower(substring(t.description FROM '^(?:[0-9-]+ +)?([^ ,0-9]+), ')) AS type,
           lower(regexp_replace(btrim(substring(t.description FROM '^(?:[0-9-]+ +)?[^ ,0-9]+, ([^,]*)')),
                                '\s+', ' ', 'g')) AS payee
    FROM txn t
    JOIN account a ON a.id = t.account_id
    WHERE a.aspsp_name = 'DNB'
      AND t.description ~ '^(?:[0-9-]+ +)?[^ ,0-9]+, '
      AND t.preliminary_ref IS NULL
), e AS (
    SELECT *, row_number() OVER (PARTITION BY account_id, booking_date, amount_minor, type, payee
                                 ORDER BY id) AS n
    FROM early
), f AS (
    SELECT *, row_number() OVER (PARTITION BY account_id, booking_date, amount_minor, type, payee
                                 ORDER BY id) AS n
    FROM final
)
SELECT e.id AS early_id, e.external_ref AS early_ref, f.id AS final_id
FROM e
JOIN f USING (account_id, booking_date, amount_minor, type, payee, n);

-- Hand marks and links follow the payment to the final row, unless that
-- row has its own. The automatic classes are recomputed after the upgrade.
DELETE FROM txn_class WHERE NOT manual
   AND (txn_id IN (SELECT early_id FROM settled) OR partner_txn_id IN (SELECT early_id FROM settled));
UPDATE txn_class c SET partner_txn_id = s.final_id FROM settled s WHERE c.partner_txn_id = s.early_id;
UPDATE txn_class c SET txn_id = s.final_id FROM settled s
 WHERE c.txn_id = s.early_id AND NOT EXISTS (SELECT 1 FROM txn_class x WHERE x.txn_id = s.final_id);
DELETE FROM txn_class WHERE txn_id IN (SELECT early_id FROM settled);

UPDATE txn_category c SET txn_id = s.final_id FROM settled s
 WHERE c.txn_id = s.early_id AND NOT EXISTS (SELECT 1 FROM txn_category x WHERE x.txn_id = s.final_id);
DELETE FROM txn_category WHERE txn_id IN (SELECT early_id FROM settled);

UPDATE business_vat c SET txn_id = s.final_id FROM settled s
 WHERE c.txn_id = s.early_id AND NOT EXISTS (SELECT 1 FROM business_vat x WHERE x.txn_id = s.final_id);
DELETE FROM business_vat WHERE txn_id IN (SELECT early_id FROM settled);

UPDATE business_expense c SET txn_id = s.final_id FROM settled s
 WHERE c.txn_id = s.early_id AND NOT EXISTS (SELECT 1 FROM business_expense x WHERE x.txn_id = s.final_id);
DELETE FROM business_expense WHERE txn_id IN (SELECT early_id FROM settled);

UPDATE lending c SET txn_id = s.final_id FROM settled s
 WHERE c.txn_id = s.early_id AND NOT EXISTS (SELECT 1 FROM lending x WHERE x.txn_id = s.final_id);
DELETE FROM lending WHERE txn_id IN (SELECT early_id FROM settled);

UPDATE txn_part c SET txn_id = s.final_id FROM settled s
 WHERE c.txn_id = s.early_id AND NOT EXISTS (SELECT 1 FROM txn_part x WHERE x.txn_id = s.final_id);

UPDATE expense_claim c SET payout_txn_id = s.final_id FROM settled s WHERE c.payout_txn_id = s.early_id;
UPDATE expense_claim_line c SET txn_id = s.final_id FROM settled s WHERE c.txn_id = s.early_id;
UPDATE trumf_txn c SET txn_id = s.final_id FROM settled s WHERE c.txn_id = s.early_id;

UPDATE txn t SET preliminary_ref = s.early_ref FROM settled s WHERE t.id = s.final_id;
DELETE FROM txn WHERE id IN (SELECT early_id FROM settled);
