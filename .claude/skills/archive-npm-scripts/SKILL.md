---
name: archive-npm-scripts
description: Audit package.json script keys, archive every completed cutover / one-off forge script into script/archives/, retire the tests that compile against them, and remove their npm keys. Takes no arguments. Use when the user asks to archive old scripts, clean up package.json, or prune finished cutovers.
---

# Archive finished cutovers and one-off scripts

Takes no arguments. The goal: `package.json` and `script/` hold only what will be run again. Finished mainnet
cutovers, one-off deploys and their verifiers move to `script/archives/` (excluded from compilation by
`skip = ["script/archives/**"]` in `foundry.toml`), the tests that import them are deleted, and their npm keys are
removed. Read `script/archives/README.md` first; it states the archive's rules.

## 1. Inventory

Dump every key with the files it references:

```bash
node -e '
const s=require("./package.json").scripts;let i=0;for(const [k,v] of Object.entries(s)){i++;
 if(k.startsWith("//")) console.log(i+" "+k+" :: "+v.slice(0,160));
 else {const m=[...v.matchAll(/(script\/[\w\/.-]+\.s\.sol|scripts?\/[\w\/.-]+\.(?:js|sh|ts)|server\/[\w\/.-]+\.js)/g)].map(x=>x[1]);
 console.log(i+"   "+k+" -> "+[...new Set(m)].join(","));}}'
```

## 2. Classify every key

**Always KEEP** (repeat, ongoing or infrastructure):
- local / anvil stack: `start:anvil`, `clean:local`, `deploy:local*`, `extract:*`, `generate:*`, `serve`, `dev`,
  `test:stable-staker`, `test:integration-*`
- Sepolia stack: `deploy:sepolia*` and every `*:sepolia` / `*:sepolia-preview` add-on, `check:sepolia-placeholders`
- wagmi hooks: `generate:hooks`, `publish:hooks`, `version:hooks`, `update:hooks`
- the tax ledger: `ledger:record`, `ledger:reprice`
- the scratchpad: `Temp:preview`, `Temp:broadcast`
- repeat operational mainnet actions: invoice payment (`pay-invoice-from-lp:*`), pooling
  (`unipooler:pool*`, `uniboost:multipool:*`, `pool-and-buyback:*`), buybacks (`nudge-discount:buy-and-burn:*`,
  `wbtc-accumulator:buy:*`), gas top-ups (`phlimbo-usdc-to-eth:*`), `mint-phusd`, `mainnet:phusd-amm-balances`,
  and parameter setters meant to be re-run with an env value (e.g. `step-lock:set-relock-cooldown:*`)
- anvil acceptance / smoke checks (`*:acceptance-local`, `*:smoke-local`, `step-lock:anvil:*`): they re-check the
  local stack whenever DeployMocks changes
- node test keys (`test:*-offchain`) whose test exercises a kept helper (e.g. a quote helper)
- existing `//...` tombstone comment keys: tests may anchor on them (`test/UniPoolerPoolGuards.t.sol` reads
  `//UniPoolerCutover`)

**ARCHIVE** (once-offs): a key whose script is a cutover, migration, one-time deploy, freeze/unfreeze/abort
recovery, snapshot or gather step for a finished migration, a read-only classifier or status check for retired
contracts, an `:etherscan` source-verification of a finished deploy, its `:verify`, or a chain key
(e.g. `sya-antimatter-cutover:*`) made only of such keys.

Confirm a cutover actually landed before archiving it: its `server/deployments/progress.<name>.1.json` must have
`"deploymentStatus": "completed"`. If a cutover is not completed, or a key is genuinely ambiguous, keep it and list
it in the report rather than guessing.

## 3. Map the compile-time dependencies

Archived files stop compiling, so anything that imports them must go too or the candidate must stay.

```bash
# scripts importing other scripts/helpers
grep -nE '^import|^\} from' script/*.s.sol script/interactions/*.sol script/helpers/*.sol | grep -vE 'forge-std|"@|"[a-z-]+/'
# tests importing scripts/helpers (multi-line imports end in `} from "../script/...";`)
grep -rnE 'from "(\.\./)+script/' test
# per helper: who still uses it
for h in $(ls script/helpers | sed 's/\.sol//'); do echo "$h: $(grep -lw "$h" script/*.sol script/interactions/*.sol script/helpers/*.sol test/*.sol test/*/*.sol | grep -v "helpers/$h.sol" | tr '\n' ' ')"; done
```

Rules:
- A test that imports an archived script, or an archived helper, is deleted (`git rm`), along with fixtures only it
  used (`test/fixtures/<name>/`) and any `test/js/*.test.js` whose npm key is removed or which asserts on removed
  keys (grep `pkg.scripts[` / `runKeyWithStubs('<key>')`).
- A helper in `script/helpers/` moves to `script/archives/helpers/` only when nothing that stays compiled uses it.
- **Kept-script tests that replay a cutover.** Fork tests for an ongoing key sometimes deploy a cutover harness in
  `setUp` (e.g. `test/helpers/NudgeDiscountHarnesses.sol` / `StepLockHarnesses.sol` subclass the cutover script).
  Then that cutover script, and every script the same harness file imports, stays compiled in `script/`. Remove
  its npm keys anyway and name it in the tombstone. Do not rewrite the kept tests in this skill; mention in the
  report that rewriting them against a post-cutover fork block would free those scripts.
- `scripts/*.js` helpers (patchers, confirmers, quoters) are not compiled. Leave them in `scripts/`.

## 4. Apply

1. `git mv script/<X>.s.sol script/archives/<X>.s.sol` for each archived script and
   `git mv script/helpers/<H>.sol script/archives/helpers/<H>.sol` for orphaned helpers.
2. `git rm` the retired tests and fixtures.
3. Edit `package.json` with a node script that drops an explicit key list (fail if any listed key is missing),
   preserves order, writes `JSON.stringify(pkg, null, 2) + "\n"`, and appends **at the end** one tombstone key
   `"//archived-<YYYY-MM-DD>"` naming what was archived and any scripts kept compiled only as test fixtures.
   Check `git diff package.json | grep '^+'` shows only the tombstone (and the comma on the previous last line).
4. Grep for references to the moved paths in `CLAUDE.md`, `script/archives/README.md`, `foundry.toml`
   (`fs_permissions`), `*.sh` and remaining tests; update live guidance to the `script/archives/` path. Leave
   historical docs under `docs/` alone.

## 5. Verify

```bash
forge build                                         # slow (minutes); must succeed
forge test --no-match-path 'test/**/*.fork.t.sol'   # non-fork suite
node --test test/js/*.test.js
# fork tests of every KEPT script (needs RPC_MAINNET), e.g.:
forge test --match-path 'test/{NudgeDiscountBuyAndBurn,SetRelockCooldownMainnet,UniPoolerPool,WbtcAccumulatorBuy,UniboostMultiPool,PayInvoiceFromLP}.fork.t.sol'
```

A failure is only caused by the archive if it is a compile error or a test referencing a removed key or file.
Tests that assert a zero placeholder in `server/deployments/mainnet-addresses.ts` fail once the relevant cutover has
been patched into the book. Those failures predate the archive; report them separately rather than "fixing" them
here.

## 6. Report

Do not commit unless asked. Tell the user: the keys removed (grouped by cutover), the scripts and helpers moved,
the tests retired, the scripts kept compiled as test fixtures and why, any ambiguous keys kept, and the build and
test results including pre-existing failures.
