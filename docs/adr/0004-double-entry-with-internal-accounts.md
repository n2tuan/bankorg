# 0004. Double-entry postings with the bank's own accounts, VND only

- Status: Accepted
- Date: 2026-10-24
- Amends: [0003](0003-fact-transaction-grain-is-the-posting-leg.md) (the bank's own accounts are now modelled)

## Context

ADR 0003 made the posting leg the grain of `fact_transaction`, but only transfers between two customers had both sides. A deposit, a withdrawal, an interest posting and a fee had one side, because the other side (cash, interest expense, fee income) belongs to the bank and was not modelled. Two things followed:

- `sum(DR) = sum(CR)` could not be tested, so a lost or doubled side went unnoticed.
- An account balance could not be rebuilt from the postings. `CURRENT_BALANCE` in the accounts feed was a random start value moved by the generator, and a reversal, a delete or a closing did not move it back. A balance history built on `fact_transaction` would disagree with the feed.

The project also carried USD accounts and credit cards, which need exchange rates and a card model that the current work does not.

## Decision

1. **Internal accounts.** The accounts feed carries three accounts of the bank, in VND, at the head office, without a customer: `CASH`, `INTEREST_EXPENSE` and `FEE_INCOME`. `dim_account.is_internal` flags them and customer marts leave them out.
2. **Every leg is balanced.** The other side of each posting is an internal account or another customer account:

   | Type | DR | CR |
   |---|---|---|
   | `OPENING_BALANCE` | `CASH` (loan: the loan account) | the account (loan: `CASH`) |
   | `DEPOSIT` | `CASH` | the account |
   | `WITHDRAWAL` | the account | `CASH` |
   | `INTEREST` | `INTEREST_EXPENSE` | the account |
   | `FEE` | the account | `FEE_INCOME` |
   | `TRANSFER_OUT` / `TRANSFER_IN` | sender | receiver |

   Both sides of a leg carry the same `transaction_type`, except a transfer (`TRANSFER_OUT` on the DR side, `TRANSFER_IN` on the CR side). The direction is always given, never derived.
3. **Balance convention.** The balance of an account is `sum(CR) - sum(DR)` of its POSTED, not deleted postings, seen from the account itself. A loan holds a negative number (the debt), `CASH` is negative, `FEE_INCOME` is positive. There is no `normal_side` column.
4. **Opening balance is a posting.** Every account starts with an `OPENING_BALANCE` leg at 00:00:00 of its open date, so the whole balance is explained by postings. `CURRENT_BALANCE` in the feed is computed from them, never set by hand.
5. **Closing is a posting.** An account that closes ends with a withdrawal (deposit account) or a payoff (loan) at 23:59:59 of the close date, which brings it to 0.
6. **Balance rules.** A CHECKING or SAVINGS account never goes below 0 and a LOAN is never overpaid. A posting that would break this becomes `FAILED` (insufficient funds); a loan repayment is capped at the debt left. A reversal is only generated when the receiver can give the money back. The rule must also hold in the past: a reversal removes an old credit that a later debit relied on, and a PENDING debit that becomes POSTED counts from its own `TRANSACTION_TS`. The daily generator therefore replays the history of the accounts of a leg in time order (`ledger.breaks`) before it accepts such a status change, and skips the change when it would break the rule (amended 2026-10-26).
7. **VND only, no cards.** USD accounts and `CREDIT_CARD` are removed from the generators and from the accepted values. Cards, principal / interest split on loans and multi-currency are later phases.
8. **Checks.** `scripts/check_feed.py` runs before every upload and stops the run on any of: unbalanced leg, balance different from the postings, a deposit account below 0, a loan above 0 (at the end, and after every posting when the history is replayed in time order), a closed account not at 0, a posting outside the life of its account, a type that does not fit the accounts of its leg. dbt adds the generic test `legs_balance` on `fact_transaction`, `accepted_values` on currency, account type and transaction type, and `relationships` that skip the internal accounts.

## Consequences

- A balance history can be computed from `fact_transaction` alone; the accounts feed `CURRENT_BALANCE` becomes a control value, not an input.
- `fact_transaction` has about twice the rows of postings that used to have one side. A query that sums `amount` over `transaction_id` still adds DR and CR together; sum by `direction`, or use a signed amount.
- A loan repayment is one lump (`DEPOSIT`) that reduces the debt. There is no interest accrual on loans, so no loan interest income account.
- `CASH` is a plug: it absorbs every cash movement and every opening balance, so its value has no business meaning.
- The generators are stricter than the source of a real bank would be. A real feed would also hold failures that cannot happen here; the checks would then run as warnings first.
- Data produced before this ADR (USD, cards, one-sided legs, hand-set balances) cannot be mixed with the new data. The environment is wiped and rebuilt from the new initial load (see `scripts/reset_environment.sh` and `scripts/snowflake_deploy.py`).
- Alternative not chosen: keep the balance as a random value and only test the legs. It leaves the balance unexplained, so a balance history built on the facts could never be checked against the feed.
