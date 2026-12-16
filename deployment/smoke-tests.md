# Live Smoke Tests — FamilyLedger on AWS

Run these after a [first deployment](./aws-deployment-and-teardown.md#3-clean-end-to-end-bootstrap-from-zero-to-working-system), after an [upgrade](./aws-deployment-and-teardown.md#44-upgrading-an-existing-sprint-23-environment-to-sprint-4), or any time you want to prove a live `dev` environment works end to end. They need the session variables from the main runbook (`ENV`, `REGION`, `ACCOUNT_ID`, `USER_POOL_ID`, `CLIENT_ID`, `API_URL`, `CLOUDFRONT_URL`) — [Step 7](./aws-deployment-and-teardown.md#step-7-synchronize-all-3-stack-outputs-to-backendenvenv--smoke-check) shows how to load them, or load them all at once with `source documentation/deployment/scripts/bash/env.sh` (PowerShell: `. documentation/deployment/scripts/powershell/env.ps1`, see [`scripts/`](./scripts/README.md)). Every section has **PowerShell 7+** and **Bash / Zsh** versions (Bash needs `curl` and `jq`).

> [!IMPORTANT]
> **Send the Cognito `IdToken`, not the `AccessToken`.** `FamilyLedgerApi` validates `aud = CognitoWebAppClientId`, which Cognito puts only in the ID token (with `email_verified = true`). An access token fails at API Gateway with `401 Unauthorized`.

---

## 1. Obtain test `IdToken`s

The production Cognito client enables only `ALLOW_USER_SRP_AUTH` (refresh tokens rotate via `/oauth2/token` with `RefreshTokenRotation` enabled), so pick one:

- **Option A — no client changes (Hosted UI):** create the users (first two commands below), open
  `https://familyledger-<ENV>-<ACCOUNT_ID>.auth.<REGION>.amazoncognito.com/login?client_id=<CLIENT_ID>&response_type=code&scope=openid+email+profile&redirect_uri=http://localhost:4200/auth/callback`,
  sign in, copy `code` from the redirect URL, and exchange it at `…/oauth2/token` (`grant_type=authorization_code`, form-encoded). Use the returned `id_token`. Repeat in a private window for the second user.
- **Option B — fast CLI flow (dev only):** temporarily enable `ADMIN_USER_PASSWORD_AUTH`, fetch tokens, and **revert immediately**.

> [!WARNING]
> `update-user-pool-client` resets every setting it is not given to the Cognito default — for example `SupportedIdentityProviders` becomes empty (the Hosted UI then fails with `/error`) and `PreventUserExistenceErrors` becomes `LEGACY` (sign-in then tells which emails have an account). So the steps below save the client's whole configuration first, change only `ExplicitAuthFlows`, and restore the saved file. Never call `update-user-pool-client` with a hand-typed list of flags.
>
> A `sam deploy` of `core` does **not** repair this drift when the template is unchanged ("No changes to deploy"). If an earlier version of this step already ran, check the client with the command in [Verify the client](#verify-the-client-after-the-revert) and repair it there.

<details open>
<summary><strong>PowerShell</strong></summary>

```powershell
if ($ENV -ne "dev") { throw "Smoke test Option B only runs against ENV=dev (current: $ENV)" }
$TEST_PASS = "Hh#" + [Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(18)) + "9!"
foreach ($u in "smoke-alice@example.com", "smoke-bob@example.com") {
  aws cognito-idp admin-create-user --user-pool-id $USER_POOL_ID --username $u --user-attributes Name=email,Value=$u Name=email_verified,Value=true --message-action SUPPRESS --region $REGION
  aws cognito-idp admin-set-user-password --user-pool-id $USER_POOL_ID --username $u --password $TEST_PASS --permanent --region $REGION
}

# Save every setting update-user-pool-client accepts, as the client has it now
$UPDATABLE = "UserPoolId", "ClientId", "ClientName", "RefreshTokenValidity", "AccessTokenValidity", "IdTokenValidity",
  "TokenValidityUnits", "ReadAttributes", "WriteAttributes", "ExplicitAuthFlows", "SupportedIdentityProviders",
  "CallbackURLs", "LogoutURLs", "DefaultRedirectURI", "AllowedOAuthFlows", "AllowedOAuthScopes",
  "AllowedOAuthFlowsUserPoolClient", "AnalyticsConfiguration", "PreventUserExistenceErrors", "EnableTokenRevocation",
  "EnablePropagateAdditionalUserContextData", "AuthSessionValidity", "RefreshTokenRotation"
$CLIENT = (aws cognito-idp describe-user-pool-client --user-pool-id $USER_POOL_ID --client-id $CLIENT_ID --region $REGION | ConvertFrom-Json).UserPoolClient
$SAVED = $CLIENT | Select-Object -Property ($UPDATABLE | Where-Object { $null -ne $CLIENT.$_ })
# Never save the admin flow: a run that stopped before its revert must not make it permanent
$SAVED.ExplicitAuthFlows = @($SAVED.ExplicitAuthFlows | Where-Object { $_ -ne "ALLOW_ADMIN_USER_PASSWORD_AUTH" })
$SAVED_FILE = Join-Path ([IO.Path]::GetTempPath()) "fl-$([IO.Path]::GetRandomFileName()).json"
$ADMIN_FILE = Join-Path ([IO.Path]::GetTempPath()) "fl-$([IO.Path]::GetRandomFileName()).json"
$SAVED | ConvertTo-Json -Depth 5 | Set-Content $SAVED_FILE

# Temporarily allow ADMIN_USER_PASSWORD_AUTH and guarantee revert on exit/error
$ADMIN = $SAVED.PSObject.Copy()
$ADMIN.ExplicitAuthFlows = @($SAVED.ExplicitAuthFlows) + "ALLOW_ADMIN_USER_PASSWORD_AUTH"
$ADMIN | ConvertTo-Json -Depth 5 | Set-Content $ADMIN_FILE

function Get-IdToken($user) {
  aws cognito-idp admin-initiate-auth --user-pool-id $USER_POOL_ID --client-id $CLIENT_ID `
    --auth-flow ADMIN_USER_PASSWORD_AUTH --auth-parameters "USERNAME=$user,PASSWORD=$TEST_PASS" `
    --region $REGION --query "AuthenticationResult.IdToken" --output text
}
try {
  aws cognito-idp update-user-pool-client --cli-input-json "file://$ADMIN_FILE" --region $REGION
  $ALICE_TOKEN = Get-IdToken "smoke-alice@example.com"
  $BOB_TOKEN   = Get-IdToken "smoke-bob@example.com"
} finally {
  aws cognito-idp update-user-pool-client --cli-input-json "file://$SAVED_FILE" --region $REGION
  Remove-Item $SAVED_FILE, $ADMIN_FILE -ErrorAction SilentlyContinue
  Remove-Variable TEST_PASS -ErrorAction SilentlyContinue
}
```

</details>

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
[ "${ENV:-}" = "dev" ] || { echo "Smoke test Option B only runs against ENV=dev (current: ${ENV:-unset})" >&2; return 1; }
TEST_PASS="Hh#$(openssl rand -base64 18)9!"
for u in smoke-alice@example.com smoke-bob@example.com; do
  aws cognito-idp admin-create-user --user-pool-id "$USER_POOL_ID" --username "$u" \
    --user-attributes Name=email,Value="$u" Name=email_verified,Value=true --message-action SUPPRESS --region "$REGION"
  aws cognito-idp admin-set-user-password --user-pool-id "$USER_POOL_ID" --username "$u" \
    --password "$TEST_PASS" --permanent --region "$REGION"
done

# Save every setting update-user-pool-client accepts, as the client has it now
SAVED_FILE="$(mktemp)"; ADMIN_FILE="$(mktemp)"
revert_smoke_client() {
  [ -f "${SAVED_FILE:-}" ] && aws cognito-idp update-user-pool-client --cli-input-json "file://$SAVED_FILE" --region "$REGION" >/dev/null || true
  rm -f "${SAVED_FILE:-}" "${ADMIN_FILE:-}"
  unset TEST_PASS
}
trap revert_smoke_client EXIT INT TERM
aws cognito-idp describe-user-pool-client --user-pool-id "$USER_POOL_ID" --client-id "$CLIENT_ID" \
  --region "$REGION" --query UserPoolClient --output json \
| jq '{UserPoolId, ClientId, ClientName, RefreshTokenValidity, AccessTokenValidity, IdTokenValidity,
       TokenValidityUnits, ReadAttributes, WriteAttributes, ExplicitAuthFlows, SupportedIdentityProviders,
       CallbackURLs, LogoutURLs, DefaultRedirectURI, AllowedOAuthFlows, AllowedOAuthScopes,
       AllowedOAuthFlowsUserPoolClient, AnalyticsConfiguration, PreventUserExistenceErrors, EnableTokenRevocation,
       EnablePropagateAdditionalUserContextData, AuthSessionValidity, RefreshTokenRotation}
      | with_entries(select(.value != null))
      | .ExplicitAuthFlows = ((.ExplicitAuthFlows // []) - ["ALLOW_ADMIN_USER_PASSWORD_AUTH"])' > "$SAVED_FILE"
# (the admin flow is never saved: a run that stopped before its revert must not make it permanent)

# Temporarily allow ADMIN_USER_PASSWORD_AUTH (only ExplicitAuthFlows changes)
jq '.ExplicitAuthFlows += ["ALLOW_ADMIN_USER_PASSWORD_AUTH"]' "$SAVED_FILE" > "$ADMIN_FILE"
aws cognito-idp update-user-pool-client --cli-input-json "file://$ADMIN_FILE" --region "$REGION"

get_id_token() {
  aws cognito-idp admin-initiate-auth --user-pool-id "$USER_POOL_ID" --client-id "$CLIENT_ID" \
    --auth-flow ADMIN_USER_PASSWORD_AUTH --auth-parameters "USERNAME=$1,PASSWORD=$TEST_PASS" \
    --region "$REGION" --query "AuthenticationResult.IdToken" --output text
}
export ALICE_TOKEN="$(get_id_token smoke-alice@example.com)"
export BOB_TOKEN="$(get_id_token smoke-bob@example.com)"

# Revert immediately and disarm trap
revert_smoke_client
trap - EXIT INT TERM
```

</details>

When finished, delete the test users (`aws cognito-idp admin-delete-user --user-pool-id <pool> --username <user> --region <region>`).

### Verify the client after the revert

Scripted: `documentation/deployment/scripts/bash/cognito-client.sh verify` (or `repair`, or `delete-test-users`); PowerShell: `cognito-client.ps1` with the same actions. See [`scripts/`](./scripts/README.md). The commands below do the same by hand.

The client must match the `FamilyLedgerWebAppClient` resource in `backend/infrastructure/sam/template.yaml`: `ExplicitAuthFlows` = `ALLOW_USER_SRP_AUTH` (no `ALLOW_ADMIN_USER_PASSWORD_AUTH`); `SupportedIdentityProviders` includes `COGNITO` (plus the Google provider when it is configured); `PreventUserExistenceErrors` = `ENABLED`; `EnableTokenRevocation` = `true`; `RefreshTokenRotation` = `ENABLED`; the callback and logout URLs you deployed `core` with.

One line, the same in PowerShell (with `$USER_POOL_ID`, `$CLIENT_ID`, `$REGION`) and Bash / Zsh (quote the variables there):

```bash
aws cognito-idp describe-user-pool-client --user-pool-id $USER_POOL_ID --client-id $CLIENT_ID --region $REGION --query "UserPoolClient.{flows:ExplicitAuthFlows,idps:SupportedIdentityProviders,existence:PreventUserExistenceErrors,revocation:EnableTokenRevocation,callbacks:CallbackURLs,logouts:LogoutURLs}"
```

**Repair** a client that an earlier version of this step changed (`PreventUserExistenceErrors` = `LEGACY`, an empty `SupportedIdentityProviders`, the admin flow left on, or callback URLs forced to CloudFront): the block saves the client, sets those values back to what `core` was deployed with (the callback and logout URLs come from the `core` stack's `CognitoCallbackUrl` / `CognitoLogoutUrl` parameters), and applies it. Each block stands alone; it needs the session variables `ENV`, `REGION`, `USER_POOL_ID`, `CLIENT_ID`.

<details open>
<summary><strong>PowerShell</strong></summary>

```powershell
$UPDATABLE = "UserPoolId", "ClientId", "ClientName", "RefreshTokenValidity", "AccessTokenValidity", "IdTokenValidity",
  "TokenValidityUnits", "ReadAttributes", "WriteAttributes", "ExplicitAuthFlows", "SupportedIdentityProviders",
  "CallbackURLs", "LogoutURLs", "DefaultRedirectURI", "AllowedOAuthFlows", "AllowedOAuthScopes",
  "AllowedOAuthFlowsUserPoolClient", "AnalyticsConfiguration", "PreventUserExistenceErrors", "EnableTokenRevocation",
  "EnablePropagateAdditionalUserContextData", "AuthSessionValidity", "RefreshTokenRotation"
$CLIENT = (aws cognito-idp describe-user-pool-client --user-pool-id $USER_POOL_ID --client-id $CLIENT_ID --region $REGION | ConvertFrom-Json).UserPoolClient
$FIXED = $CLIENT | Select-Object -Property ($UPDATABLE | Where-Object { $null -ne $CLIENT.$_ })
$CORE_PARAMS = (aws cloudformation describe-stacks --stack-name "familyledger-core-$ENV" --region $REGION | ConvertFrom-Json).Stacks[0].Parameters
$CALLBACK = ($CORE_PARAMS | Where-Object ParameterKey -eq "CognitoCallbackUrl").ParameterValue
$LOGOUT   = ($CORE_PARAMS | Where-Object ParameterKey -eq "CognitoLogoutUrl").ParameterValue
$IDPS = @(@($CLIENT.SupportedIdentityProviders) + "COGNITO" | Where-Object { $_ } | Select-Object -Unique)
$FIXED | Add-Member -Force -NotePropertyName PreventUserExistenceErrors -NotePropertyValue "ENABLED"
$FIXED | Add-Member -Force -NotePropertyName EnableTokenRevocation -NotePropertyValue $true
$FIXED | Add-Member -Force -NotePropertyName SupportedIdentityProviders -NotePropertyValue $IDPS
$FIXED | Add-Member -Force -NotePropertyName ExplicitAuthFlows -NotePropertyValue @("ALLOW_USER_SRP_AUTH")
$FIXED | Add-Member -Force -NotePropertyName CallbackURLs -NotePropertyValue @($CALLBACK)
$FIXED | Add-Member -Force -NotePropertyName LogoutURLs -NotePropertyValue @($LOGOUT)
$FIX_FILE = Join-Path ([IO.Path]::GetTempPath()) "familyledger-client-fixed.json"
$FIXED | ConvertTo-Json -Depth 5 | Set-Content $FIX_FILE
aws cognito-idp update-user-pool-client --cli-input-json "file://$FIX_FILE" --region $REGION
Remove-Item $FIX_FILE
```

</details>

<details>
<summary><strong>Bash / Zsh</strong></summary>

```bash
core_param() {
  aws cloudformation describe-stacks --stack-name "familyledger-core-$ENV" --region "$REGION" \
    --query "Stacks[0].Parameters[?ParameterKey=='$1'].ParameterValue" --output text
}
CALLBACK="$(core_param CognitoCallbackUrl)"; LOGOUT="$(core_param CognitoLogoutUrl)"
FIX_FILE="$(mktemp)"
aws cognito-idp describe-user-pool-client --user-pool-id "$USER_POOL_ID" --client-id "$CLIENT_ID" \
  --region "$REGION" --query UserPoolClient --output json \
| jq --arg callback "$CALLBACK" --arg logout "$LOGOUT" \
  '{UserPoolId, ClientId, ClientName, RefreshTokenValidity, AccessTokenValidity, IdTokenValidity,
    TokenValidityUnits, ReadAttributes, WriteAttributes, ExplicitAuthFlows, SupportedIdentityProviders,
    CallbackURLs, LogoutURLs, DefaultRedirectURI, AllowedOAuthFlows, AllowedOAuthScopes,
    AllowedOAuthFlowsUserPoolClient, AnalyticsConfiguration, PreventUserExistenceErrors, EnableTokenRevocation,
    EnablePropagateAdditionalUserContextData, AuthSessionValidity, RefreshTokenRotation}
   | with_entries(select(.value != null))
   | .PreventUserExistenceErrors = "ENABLED" | .EnableTokenRevocation = true
   | .SupportedIdentityProviders = ((.SupportedIdentityProviders // []) + ["COGNITO"] | unique)
   | .ExplicitAuthFlows = ["ALLOW_USER_SRP_AUTH"]
   | .CallbackURLs = [$callback] | .LogoutURLs = [$logout]' > "$FIX_FILE"
aws cognito-idp update-user-pool-client --cli-input-json "file://$FIX_FILE" --region "$REGION"
rm -f "$FIX_FILE"
```

</details>

Then run the verify command again.

---

## 2. API verification (accounts, ledger, idempotency, immutability)

Exercises `family_service` (`GET /profile/families` returns `member_id` + `permissions`), `accounts_service` (`POST`/`GET`/`PUT /accounts`, `GET /accounts/{id}/snapshots`) and `ledger_service` (`GET /categories`, `POST /transactions` create / idempotent replay / `409` conflict, keyset `GET /transactions`, `PUT /transactions/{id}` → `405`, `POST /transactions/{id}/amend`, `DELETE /transactions/{id}`). Expected result of each step is in the comment above it.

<details open>
<summary><strong>PowerShell</strong></summary>

```powershell
function Invoke-FlApi {
    param([string]$Method, [string]$Path, [string]$Token = "", [string]$FamilyId = "", [object]$Body = $null)
    $headers = @{}
    if ($Token)    { $headers["Authorization"] = "Bearer $Token" }
    if ($FamilyId) { $headers["X-Family-Id"]   = $FamilyId }
    $params = @{ Method = $Method; Uri = "$API_URL$Path"; Headers = $headers; ContentType = "application/json" }
    if ($null -ne $Body) { $params["Body"] = ($Body | ConvertTo-Json -Depth 6 -Compress) }
    try {
        $resp = Invoke-WebRequest @params
        $json = if ($resp.Content) { $resp.Content | ConvertFrom-Json } else { $null }
        [PSCustomObject]@{ Status = [int]$resp.StatusCode; Body = $json }
    } catch {
        $status = [int]$_.Exception.Response.StatusCode
        $raw = if ($_.ErrorDetails.Message) { $_.ErrorDetails.Message } else { "" }
        $json = if ($raw) { try { $raw | ConvertFrom-Json } catch { $raw } } else { $null }
        [PSCustomObject]@{ Status = $status; Body = $json }
    }
}

# 1. Create a family; GET /profile/families -> 200 with member_id, role, permissions
$fam = Invoke-FlApi POST "/families" -Token $ALICE_TOKEN -Body @{ name = "Smoke Family"; home_currency = "USD"; owner_display_name = "Alice" }
$FAMILY_ID = $fam.Body.id
$prof = Invoke-FlApi GET "/profile/families" -Token $ALICE_TOKEN
$m = ($prof.Body.items | Where-Object { $_.family.id -eq $FAMILY_ID }).membership
"1. profile -> $($prof.Status) (member_id=$($m.member_id), role=$($m.role), perms=$($m.permissions.Count))"

# 2. Accounts POST/GET/PUT -> 201/200/200
$accCreate = Invoke-FlApi POST "/accounts" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    name = "Main Checking"; kind = "bank_account"; currency = "USD"; opening_balance = "1000.00"; included_in_budget = $true }
$ACC_ID = $accCreate.Body.id
$accList = Invoke-FlApi GET "/accounts" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$accPut = Invoke-FlApi PUT "/accounts/$ACC_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    name = "Primary Checking"; bank_name = "Demo Bank"; included_in_budget = $true }
"2. accounts -> $($accCreate.Status)/$($accList.Status)/$($accPut.Status) (balance=$($accPut.Body.current_balance.amount))"

# 3. GET /categories -> 200 with >= 16 system categories
$cats = Invoke-FlApi GET "/categories" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$GROCERIES_ID = ($cats.Body.items | Where-Object { $_.name -eq "Groceries" -and $_.is_system }).id
"3. categories -> $($cats.Status) (system=$(($cats.Body.items | Where-Object { $_.is_system }).Count))"

# 4. POST /transactions -> 201; identical replay -> 200 (same id); changed payload -> 409 IDEMPOTENCY_CONFLICT
$txBody = @{
    kind = "expense"; amount = @{ amount = "45.50"; currency = "USD" }
    source_account_id = $ACC_ID; category_id = $GROCERIES_ID; description = "Weekly groceries"
    occurred_at = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    idempotency_key = [guid]::NewGuid().Guid
}
$tx1 = Invoke-FlApi POST "/transactions" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $txBody
$TX_ID = $tx1.Body.id
$txReplay = Invoke-FlApi POST "/transactions" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $txBody
$conflictBody = $txBody.Clone(); $conflictBody["amount"] = @{ amount = "99.00"; currency = "USD" }
$txConflict = Invoke-FlApi POST "/transactions" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $conflictBody
"4. create=$($tx1.Status) replay=$($txReplay.Status) same_id=$($tx1.Body.id -eq $txReplay.Body.id) conflict=$($txConflict.Status) ($($txConflict.Body.code))"

# 5. GET /transactions?limit=1 -> 200 with items, has_more, next_cursor (keyset pagination)
$page1 = Invoke-FlApi GET "/transactions?limit=1" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"5. list -> $($page1.Status) (count=$($page1.Body.items.Count), has_more=$($page1.Body.has_more))"

# 6. PUT /transactions/{id} -> 405 METHOD_NOT_ALLOWED (ledger is immutable, ADR-0012)
$txPut = Invoke-FlApi PUT "/transactions/$TX_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $txBody
"6. put -> $($txPut.Status) ($($txPut.Body.code))"

# 7. POST /transactions/{id}/amend -> 201 { reversal, corrected }; derived balance 1000.00 - 50.00 = 950.00
$amendBody = $txBody.Clone()
$amendBody["amount"] = @{ amount = "50.00"; currency = "USD" }
$amendBody["idempotency_key"] = [guid]::NewGuid().Guid
$amend = Invoke-FlApi POST "/transactions/$TX_ID/amend" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $amendBody
$CORRECTED_ID = $amend.Body.corrected.id
$acc1 = Invoke-FlApi GET "/accounts/$ACC_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"7. amend -> $($amend.Status) (derived_balance=$($acc1.Body.current_balance.amount))"

# 8. DELETE /transactions/{corrected id} -> 204; derived balance returns to 1000.00
$del = Invoke-FlApi DELETE "/transactions/$CORRECTED_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$acc2 = Invoke-FlApi GET "/accounts/$ACC_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"8. delete -> $($del.Status) (derived_balance=$($acc2.Body.current_balance.amount))"

# 9. GET /accounts/{id}/snapshots -> 200 { items, next_cursor, has_more }
$snaps = Invoke-FlApi GET "/accounts/$ACC_ID/snapshots" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"9. snapshots -> $($snaps.Status) (items=$($snaps.Body.items.Count))"
```

</details>

<details>
<summary><strong>Bash / Zsh</strong> (needs <code>curl</code> and <code>jq</code>)</summary>

```bash
# fl_api METHOD PATH [TOKEN] [FAMILY_ID] [JSON_BODY]  ->  sets STATUS and BODY
fl_api() {
  local method=$1 path=$2 token=${3:-} family=${4:-} body=${5:-}
  local args=(-sS -X "$method" -H "Content-Type: application/json" -w $'\n%{http_code}')
  [ -n "$token" ]  && args+=(-H "Authorization: Bearer $token")
  [ -n "$family" ] && args+=(-H "X-Family-Id: $family")
  [ -n "$body" ]   && args+=(-d "$body")
  local out; out="$(curl "${args[@]}" "$API_URL$path")"
  STATUS="${out##*$'\n'}"; BODY="${out%$'\n'*}"
}
uuid() { uuidgen | tr '[:upper:]' '[:lower:]'; }
A="$ALICE_TOKEN"

# 1. Create a family; GET /profile/families -> 200 with member_id, role, permissions
fl_api POST /families "$A" "" '{"name":"Smoke Family","home_currency":"USD","owner_display_name":"Alice"}'
FAMILY_ID="$(jq -r .id <<<"$BODY")"
fl_api GET /profile/families "$A"
echo "1. profile -> $STATUS $(jq -c --arg f "$FAMILY_ID" '.items[] | select(.family.id==$f) | .membership | {member_id, role, perms: (.permissions|length)}' <<<"$BODY")"

# 2. Accounts POST/GET/PUT -> 201/200/200
fl_api POST /accounts "$A" "$FAMILY_ID" '{"name":"Main Checking","kind":"bank_account","currency":"USD","opening_balance":"1000.00","included_in_budget":true}'
S1=$STATUS; ACC_ID="$(jq -r .id <<<"$BODY")"
fl_api GET /accounts "$A" "$FAMILY_ID"; S2=$STATUS
fl_api PUT "/accounts/$ACC_ID" "$A" "$FAMILY_ID" '{"name":"Primary Checking","bank_name":"Demo Bank","included_in_budget":true}'
echo "2. accounts -> $S1/$S2/$STATUS (balance=$(jq -r .current_balance.amount <<<"$BODY"))"

# 3. GET /categories -> 200 with >= 16 system categories
fl_api GET /categories "$A" "$FAMILY_ID"
GROCERIES_ID="$(jq -r '.items[] | select(.name=="Groceries" and .is_system) | .id' <<<"$BODY")"
echo "3. categories -> $STATUS (system=$(jq '[.items[] | select(.is_system)] | length' <<<"$BODY"))"

# 4. POST /transactions -> 201; identical replay -> 200 (same id); changed payload -> 409 IDEMPOTENCY_CONFLICT
TX_BODY="$(jq -nc --arg acc "$ACC_ID" --arg cat "$GROCERIES_ID" --arg key "$(uuid)" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{kind:"expense", amount:{amount:"45.50",currency:"USD"}, source_account_id:$acc, category_id:$cat,
    description:"Weekly groceries", occurred_at:$at, idempotency_key:$key}')"
fl_api POST /transactions "$A" "$FAMILY_ID" "$TX_BODY"; C1=$STATUS; TX_ID="$(jq -r .id <<<"$BODY")"
fl_api POST /transactions "$A" "$FAMILY_ID" "$TX_BODY"; C2=$STATUS; SAME="$([ "$(jq -r .id <<<"$BODY")" = "$TX_ID" ] && echo true || echo false)"
fl_api POST /transactions "$A" "$FAMILY_ID" "$(jq -c '.amount.amount="99.00"' <<<"$TX_BODY")"
echo "4. create=$C1 replay=$C2 same_id=$SAME conflict=$STATUS ($(jq -r .code <<<"$BODY"))"

# 5. GET /transactions?limit=1 -> 200 with items, has_more, next_cursor (keyset pagination)
fl_api GET "/transactions?limit=1" "$A" "$FAMILY_ID"
echo "5. list -> $STATUS (count=$(jq '.items|length' <<<"$BODY"), has_more=$(jq .has_more <<<"$BODY"))"

# 6. PUT /transactions/{id} -> 405 METHOD_NOT_ALLOWED (ledger is immutable, ADR-0012)
fl_api PUT "/transactions/$TX_ID" "$A" "$FAMILY_ID" "$TX_BODY"
echo "6. put -> $STATUS ($(jq -r .code <<<"$BODY"))"

# 7. POST /transactions/{id}/amend -> 201 { reversal, corrected }; derived balance 1000.00 - 50.00 = 950.00
AMEND_BODY="$(jq -c --arg key "$(uuid)" '.amount.amount="50.00" | .idempotency_key=$key' <<<"$TX_BODY")"
fl_api POST "/transactions/$TX_ID/amend" "$A" "$FAMILY_ID" "$AMEND_BODY"
S=$STATUS; CORRECTED_ID="$(jq -r .corrected.id <<<"$BODY")"
fl_api GET "/accounts/$ACC_ID" "$A" "$FAMILY_ID"
echo "7. amend -> $S (derived_balance=$(jq -r .current_balance.amount <<<"$BODY"))"

# 8. DELETE /transactions/{corrected id} -> 204; derived balance returns to 1000.00
fl_api DELETE "/transactions/$CORRECTED_ID" "$A" "$FAMILY_ID"; S=$STATUS
fl_api GET "/accounts/$ACC_ID" "$A" "$FAMILY_ID"
echo "8. delete -> $S (derived_balance=$(jq -r .current_balance.amount <<<"$BODY"))"

# 9. GET /accounts/{id}/snapshots -> 200 { items, next_cursor, has_more }
fl_api GET "/accounts/$ACC_ID/snapshots" "$A" "$FAMILY_ID"
echo "9. snapshots -> $STATUS (items=$(jq '.items|length' <<<"$BODY"))"
```

</details>

Also confirm there are no `ERROR` entries after the run (verifies `familyledger_app` connectivity, OCC retries and EventBridge delivery):

```bash
aws logs tail "/aws/lambda/familyledger-family-service-${ENV}"   --since 10m --region "$REGION"
aws logs tail "/aws/lambda/familyledger-accounts-service-${ENV}" --since 10m --region "$REGION"
aws logs tail "/aws/lambda/familyledger-ledger-service-${ENV}"   --since 10m --region "$REGION"
aws logs tail "/aws/lambda/familyledger-snapshot-worker-${ENV}"  --since 10m --region "$REGION"
```

### 2B. Snapshot worker (optional, ADR-0006)

Steps 4–8 published `TransactionRecorded` / `TransactionReversed` / `TransactionDeleted`, so the worker has already received a few SQS batches. There were no snapshots for the account yet, so those batches were no-ops. To exercise the write path:

```bash
# a) The pipeline is wired: event source mapping Enabled, both schedules ENABLED, DLQ empty
aws lambda list-event-source-mappings --function-name "familyledger-snapshot-worker-${ENV}" --region "$REGION" --query "EventSourceMappings[].State"
aws scheduler list-schedules --name-prefix "familyledger-snapshot-" --region "$REGION" --query "Schedules[].[Name,State]"
DLQ_URL="$(aws cloudformation describe-stacks --stack-name "familyledger-services-${ENV}" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='SnapshotEventsDeadLetterQueueUrl'].OutputValue" --output text)"
aws sqs get-queue-attributes --queue-url "$DLQ_URL" --attribute-names ApproximateNumberOfMessages --region "$REGION"   # "0"

# b) Close the previous month for every active account, then sweep (both idempotent; safe to repeat)
aws lambda invoke --function-name "familyledger-snapshot-worker-${ENV}" --region "$REGION" \
  --cli-binary-format raw-in-base64-out --payload '{"job":"month_end_close"}' /dev/stdout
aws lambda invoke --function-name "familyledger-snapshot-worker-${ENV}" --region "$REGION" \
  --cli-binary-format raw-in-base64-out --payload '{"job":"nightly_sweep"}' /dev/stdout

# c) GET /accounts/{id}/snapshots -> items[0] has year_month = previous month, closing_balance = the opening
#    balance, and an `as_of` about 6 minutes before computed_at. GET /accounts/{id} balance is unchanged (1000.00).
fl_api GET "/accounts/$ACC_ID/snapshots" "$A" "$FAMILY_ID"
jq '.items[0] | {year_month, closing_balance, computed_at, as_of}' <<<"$BODY"
```

Running `month_end_close` within the first 6 minutes of a UTC month logs `MonthNotClosed` and writes nothing. That is expected (ADR-0006 D7).

### 2C. Debt Planner, Async Ledgerization & Payoff Plan (Sprint 4)

Exercises `debt_planner_service` (`GET /loan-kinds`, `POST /loans`, `GET /loans/{id}` with `suggested_next_payment`, `POST /loans/{id}/payments` create + idempotent replay, `POST /loans/repayment-plan/generate`, `POST /loans/{id}/payments/{payment_id}/reverse`) plus asynchronous `ledger_events` and `debt_events` choreography (ADR-0009). Reuses `$FAMILY_ID`, `$ACC_ID`, and `$ALICE_TOKEN` (`$A`) from §2.

<details open>
<summary><strong>PowerShell</strong></summary>

```powershell
# 1. GET /loan-kinds -> 200 with >= 11 seeded system kinds
$kinds = Invoke-FlApi GET "/loan-kinds" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$MORTGAGE_ID = ($kinds.Body.items | Where-Object { $_.code -eq "mortgage" -and $_.is_system }).id
"1. loan-kinds -> $($kinds.Status) (system=$(($kinds.Body.items | Where-Object { $_.is_system }).Count))"

# 2. POST /loans -> 201; GET /loans/{id} -> 200 (suggested_next_payment present, balance_source == "manual")
$today = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd")
$loanCreate = Invoke-FlApi POST "/loans" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    name = "Smoke Mortgage"; lender = "Demo Bank"; loan_kind_id = $MORTGAGE_ID
    principal = @{ amount = "10000.00"; currency = "USD" }
    current_balance = @{ amount = "1000.00"; currency = "USD" }
    annual_interest_rate_percent = "12.00"
    monthly_payment = @{ amount = "250.00"; currency = "USD" }
    next_payment_date = $today; opened_date = $today
}
$LOAN_ID = $loanCreate.Body.id
$loanGet = Invoke-FlApi GET "/loans/$LOAN_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"2. loan create=$($loanCreate.Status) get=$($loanGet.Status) source=$($loanGet.Body.balance_source) due_day=$($loanGet.Body.payment_due_day) suggested_interest=$($loanGet.Body.suggested_next_payment.interest_portion.amount)"

# 3. POST /loans/{id}/payments -> 201; identical replay -> 200 (same id)
$payBody = @{
    amount = @{ amount = "250.00"; currency = "USD" }
    principal_portion = @{ amount = "240.00"; currency = "USD" }
    interest_portion = @{ amount = "10.00"; currency = "USD" }
    purpose = "installment"   # required (IMP-4); an installment moves next_payment_date one period
    paid_date = $today; source_account_id = $ACC_ID; idempotency_key = [guid]::NewGuid().Guid
}
$pay1 = Invoke-FlApi POST "/loans/$LOAN_ID/payments" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $payBody
$PAY_ID = $pay1.Body.id
$payReplay = Invoke-FlApi POST "/loans/$LOAN_ID/payments" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $payBody
"3. pay=$($pay1.Status) replay=$($payReplay.Status) same_id=$($pay1.Body.id -eq $payReplay.Body.id) loan_bal=$($pay1.Body.remaining_balance.amount)"

# 4. Wait briefly for EventBridge -> SQS -> ledger_events -> debt_events choreography
Start-Sleep -Seconds 5
$payList = Invoke-FlApi GET "/loans/$LOAN_ID/payments" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$txList = Invoke-FlApi GET "/transactions?kind=loan_payment&limit=5" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$accAfterPay = Invoke-FlApi GET "/accounts/$ACC_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$pItem = ($payList.Body.items | Where-Object { $_.id -eq $PAY_ID })
"4. ledger_status=$($pItem.ledger_status) linked_tx=$($pItem.linked_transaction_id) tx_desc=$($txList.Body.items[0].description) acc_bal=$($accAfterPay.Body.current_balance.amount)"

# 5. POST /loans/repayment-plan/generate -> 200 (route wins over /loans/{id}, compute-only)
$plan = Invoke-FlApi POST "/loans/repayment-plan/generate" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    strategy = "avalanche"; extra_budget = @{ amount = "100.00"; currency = "USD" }
}
"5. plan -> $($plan.Status) months=$($plan.Body.summary.months) baseline=$($plan.Body.baseline.months) interest_saved=$($plan.Body.interest_saved.amount)"

# 6. POST /loans/{id}/payments/{payment_id}/reverse -> 200; wait 5s and verify loan & account balances restored
$rev = Invoke-FlApi POST "/loans/$LOAN_ID/payments/$PAY_ID/reverse" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
Start-Sleep -Seconds 5
$loanAfterRev = Invoke-FlApi GET "/loans/$LOAN_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$accAfterRev = Invoke-FlApi GET "/accounts/$ACC_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"6. reverse -> $($rev.Status) restored_loan_bal=$($loanAfterRev.Body.current_balance.amount) restored_acc_bal=$($accAfterRev.Body.current_balance.amount)"
```

</details>

<details>
<summary><strong>Bash / Zsh</strong> (needs <code>curl</code> and <code>jq</code>)</summary>

```bash
# 1. GET /loan-kinds -> 200 with >= 11 seeded system kinds
fl_api GET /loan-kinds "$A" "$FAMILY_ID"
MORTGAGE_ID="$(jq -r '.items[] | select(.code=="mortgage" and .is_system) | .id' <<<"$BODY")"
echo "1. loan-kinds -> $STATUS (system=$(jq '[.items[] | select(.is_system)] | length' <<<"$BODY"))"

# 2. POST /loans -> 201; GET /loans/{id} -> 200
TODAY="$(date -u +%Y-%m-%d)"
LOAN_BODY="$(jq -nc --arg k "$MORTGAGE_ID" --arg d "$TODAY" \
  '{name:"Smoke Mortgage", lender:"Demo Bank", loan_kind_id:$k,
    principal:{amount:"10000.00",currency:"USD"}, current_balance:{amount:"1000.00",currency:"USD"},
    annual_interest_rate_percent:"12.00", monthly_payment:{amount:"250.00",currency:"USD"},
    next_payment_date:$d, opened_date:$d}')"
fl_api POST /loans "$A" "$FAMILY_ID" "$LOAN_BODY"; S1=$STATUS; LOAN_ID="$(jq -r .id <<<"$BODY")"
fl_api GET "/loans/$LOAN_ID" "$A" "$FAMILY_ID"
echo "2. loan create=$S1 get=$STATUS source=$(jq -r .balance_source <<<"$BODY") due_day=$(jq -r .payment_due_day <<<"$BODY") suggested_interest=$(jq -r .suggested_next_payment.interest_portion.amount <<<"$BODY")"

# 3. POST /loans/{id}/payments -> 201; identical replay -> 200 (same id)
PAY_BODY="$(jq -nc --arg acc "$ACC_ID" --arg d "$TODAY" --arg key "$(uuid)" \
  '{amount:{amount:"250.00",currency:"USD"}, principal_portion:{amount:"240.00",currency:"USD"},
    interest_portion:{amount:"10.00",currency:"USD"}, purpose:"installment",
    paid_date:$d, source_account_id:$acc, idempotency_key:$key}')"   # purpose is required (IMP-4)
fl_api POST "/loans/$LOAN_ID/payments" "$A" "$FAMILY_ID" "$PAY_BODY"; S1=$STATUS; PAY_ID="$(jq -r .id <<<"$BODY")"; RBAL="$(jq -r .remaining_balance.amount <<<"$BODY")"
fl_api POST "/loans/$LOAN_ID/payments" "$A" "$FAMILY_ID" "$PAY_BODY"; S2=$STATUS; SAME="$([ "$(jq -r .id <<<"$BODY")" = "$PAY_ID" ] && echo true || echo false)"
echo "3. pay=$S1 replay=$S2 same_id=$SAME loan_bal=$RBAL"

# 4. Wait briefly for EventBridge -> SQS -> ledger_events -> debt_events choreography
sleep 5
fl_api GET "/loans/$LOAN_ID/payments" "$A" "$FAMILY_ID"; PAY_RES="$BODY"
fl_api GET "/transactions?kind=loan_payment&limit=5" "$A" "$FAMILY_ID"; TX_RES="$BODY"
fl_api GET "/accounts/$ACC_ID" "$A" "$FAMILY_ID"
echo "4. ledger_status=$(jq -r --arg id "$PAY_ID" '.items[] | select(.id==$id) | .ledger_status' <<<"$PAY_RES") tx_desc=$(jq -r '.items[0].description' <<<"$TX_RES") acc_bal=$(jq -r .current_balance.amount <<<"$BODY")"

# 5. POST /loans/repayment-plan/generate -> 200 (static route wins over /loans/{id})
fl_api POST /loans/repayment-plan/generate "$A" "$FAMILY_ID" '{"strategy":"avalanche","extra_budget":{"amount":"100.00","currency":"USD"}}'
echo "5. plan -> $STATUS months=$(jq .summary.months <<<"$BODY") baseline=$(jq .baseline.months <<<"$BODY") interest_saved=$(jq -r .interest_saved.amount <<<"$BODY")"

# 6. POST /loans/{id}/payments/{payment_id}/reverse -> 200; wait 5s and verify loan & account restored
fl_api POST "/loans/$LOAN_ID/payments/$PAY_ID/reverse" "$A" "$FAMILY_ID"; S=$STATUS
sleep 5
fl_api GET "/loans/$LOAN_ID" "$A" "$FAMILY_ID"; LBAL="$(jq -r .current_balance.amount <<<"$BODY")"
fl_api GET "/accounts/$ACC_ID" "$A" "$FAMILY_ID"
echo "6. reverse -> $S restored_loan_bal=$LBAL restored_acc_bal=$(jq -r .current_balance.amount <<<"$BODY")"
```

</details>

Confirm zero `ERROR` logs in `debt-planner-service`, `ledger-events`, and `debt-events`, check empty DLQs, and exercise a manual reconciliation sweep:

```bash
aws logs tail "/aws/lambda/familyledger-debt-planner-service-${ENV}" --since 10m --region "$REGION"
aws logs tail "/aws/lambda/familyledger-ledger-events-${ENV}"        --since 10m --region "$REGION"
aws logs tail "/aws/lambda/familyledger-debt-events-${ENV}"          --since 10m --region "$REGION"
aws lambda invoke --function-name "familyledger-debt-events-${ENV}" --region "$REGION" \
  --cli-binary-format raw-in-base64-out --payload '{"job":"reconciliation_sweep"}' /dev/stdout
```

### 2D. Sprint 5: FX rates, credit-card linking, stored plans, cross-currency payments

Exercises `GET /exchange-rates` (`FX-07`), registering a credit-card loan linked to a card with its derived balance (`LN-57`, `LN-25`) and a payment into the card (`LN-26`, `LD-33` (c)), stored plans with `is_stale` (`LN-52..54`), and a cross-currency payment from an `MDL` account with its dual-amount ledger row and reversal (`LN-55..56`, `LD-33` (b), `LD-31`). Run after §2C in the same shell: reuses `$FAMILY_ID`, `$ACC_ID` (`USD`, balance `1000.00`), `$LOAN_ID` (`Smoke Mortgage`, `USD`, balance `1000.00` after the §2C reversal) and `$GROCERIES_ID`. **Run the exchange-rate fetch first** ([runbook §4.9](./aws-deployment-and-teardown.md#49-exchange-rate-fetcher-operations-exchange_rate_fetcher)); without rates step 1 returns `422`. The `source_amount` of step 5 is a fixed `4400.00 MDL`, not computed from the fetched rate: the API stores what the payer states (`LN-55`).

<details open>
<summary><strong>PowerShell</strong></summary>

```powershell
# 1. GET /exchange-rates -> direct BNM and ECB rows; an unknown pair -> 422
$r1 = Invoke-FlApi GET "/exchange-rates?base_currency=MDL&quote_currency=USD" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$r2 = Invoke-FlApi GET "/exchange-rates?base_currency=USD&quote_currency=EUR" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$r3 = Invoke-FlApi GET "/exchange-rates?base_currency=USD&quote_currency=AAA" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"1. fx mdl_usd=$($r1.Status) provider=$($r1.Body.provider) derived=$($r1.Body.is_derived) rate=$($r1.Body.rate) date=$($r1.Body.rate_date) | usd_eur=$($r2.Status) provider=$($r2.Body.provider) | bad_pair=$($r3.Status) $($r3.Body.code)"

# 2. Credit card with 300.00 spending; credit-card loan registered and linked in one step -> balance derived from the card
$today = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd")
$card = Invoke-FlApi POST "/accounts" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{ name = "Smoke Card"; kind = "credit_card"; currency = "USD"; opening_balance = "0.00"; included_in_budget = $true }
$CARD_ID = $card.Body.id
$spend = Invoke-FlApi POST "/transactions" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    kind = "expense"; amount = @{ amount = "300.00"; currency = "USD" }; source_account_id = $CARD_ID; category_id = $GROCERIES_ID
    description = "Card spending"; occurred_at = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ"); idempotency_key = [guid]::NewGuid().Guid
}
$kinds = Invoke-FlApi GET "/loan-kinds" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$CC_KIND_ID = ($kinds.Body.items | Where-Object { $_.code -eq "credit_card" -and $_.is_system }).id
$cardLoan = Invoke-FlApi POST "/loans" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    name = "Smoke Card Loan"; loan_kind_id = $CC_KIND_ID; linked_account_id = $CARD_ID
    principal = @{ amount = "300.00"; currency = "USD" }; annual_interest_rate_percent = "24.00"
    monthly_payment = @{ amount = "50.00"; currency = "USD" }; next_payment_date = $today; opened_date = $today
}
$CARD_LOAN_ID = $cardLoan.Body.id
"2. card loan card=$($card.Status) spend=$($spend.Status) loan=$($cardLoan.Status) source=$($cardLoan.Body.balance_source) linked=$($cardLoan.Body.linked_account_id -eq $CARD_ID) bal=$($cardLoan.Body.current_balance.amount)"

# 3. Payment on the linked loan goes into the card (principal only)
$cardPay = Invoke-FlApi POST "/loans/$CARD_LOAN_ID/payments" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    amount = @{ amount = "100.00"; currency = "USD" }; principal_portion = @{ amount = "100.00"; currency = "USD" }
    interest_portion = @{ amount = "0.00"; currency = "USD" }; purpose = "extra"
    paid_date = $today; source_account_id = $ACC_ID; idempotency_key = [guid]::NewGuid().Guid
}
Start-Sleep -Seconds 5
$cardPays = Invoke-FlApi GET "/loans/$CARD_LOAN_ID/payments" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$cardAcc = Invoke-FlApi GET "/accounts/$CARD_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$cardLoanGet = Invoke-FlApi GET "/loans/$CARD_LOAN_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$acc = Invoke-FlApi GET "/accounts/$ACC_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"3. linked pay=$($cardPay.Status) dest_is_card=$($cardPay.Body.destination_account_id -eq $CARD_ID) ledger_status=$($cardPays.Body.items[0].ledger_status) card_bal=$($cardAcc.Body.current_balance.amount) loan_bal=$($cardLoanGet.Body.current_balance.amount) acc_bal=$($acc.Body.current_balance.amount)"

# 4. Stored plan: generate stores it; GET returns the same plan, not stale
$gen = Invoke-FlApi POST "/loans/repayment-plan/generate" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{ strategy = "avalanche"; extra_budget = @{ amount = "100.00"; currency = "USD" } }
$stored = Invoke-FlApi GET "/loans/repayment-plan?strategy=avalanche" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"4. stored plan generate=$($gen.Status) stale=$($gen.Body.is_stale) get=$($stored.Status) same_plan=$($gen.Body.plan_id -eq $stored.Body.plan_id) stale=$($stored.Body.is_stale)"

# 5. MDL account pays the USD mortgage: source_amount required; with it -> 201
$mdl = Invoke-FlApi POST "/accounts" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{ name = "Smoke Lei"; kind = "bank_account"; currency = "MDL"; opening_balance = "10000.00"; included_in_budget = $true }
$MDL_ID = $mdl.Body.id
$xBody = @{
    amount = @{ amount = "250.00"; currency = "USD" }; principal_portion = @{ amount = "240.00"; currency = "USD" }
    interest_portion = @{ amount = "10.00"; currency = "USD" }; purpose = "installment"
    paid_date = $today; source_account_id = $MDL_ID; idempotency_key = [guid]::NewGuid().Guid
}
$noSource = Invoke-FlApi POST "/loans/$LOAN_ID/payments" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $xBody
$xBody.source_amount = @{ amount = "4400.00"; currency = "MDL" }
$xBody.idempotency_key = [guid]::NewGuid().Guid
$xPay = Invoke-FlApi POST "/loans/$LOAN_ID/payments" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $xBody
$X_PAY_ID = $xPay.Body.id
"5. cross-currency missing_source=$($noSource.Status) $($noSource.Body.code) pay=$($xPay.Status) source_amount=$($xPay.Body.source_amount.amount) $($xPay.Body.source_amount.currency) loan_bal=$($xPay.Body.remaining_balance.amount)"

# 6. Ledger row: amount = what left the MDL account, destination_amount = loan amount; plan is now stale
Start-Sleep -Seconds 5
$xPays = Invoke-FlApi GET "/loans/$LOAN_ID/payments" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$xItem = $xPays.Body.items | Where-Object { $_.id -eq $X_PAY_ID }
$xTxList = Invoke-FlApi GET "/transactions?kind=loan_payment&limit=10" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$xTx = [PSCustomObject]@{ Body = ($xTxList.Body.items | Where-Object { $_.id -eq $xItem.linked_transaction_id }) }
$mdlAcc = Invoke-FlApi GET "/accounts/$MDL_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$stale = Invoke-FlApi GET "/loans/repayment-plan?strategy=avalanche" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"6. ledger_status=$($xItem.ledger_status) tx_amount=$($xTx.Body.amount.amount) $($xTx.Body.amount.currency) tx_dest=$($xTx.Body.destination_amount.amount) $($xTx.Body.destination_amount.currency) mdl_bal=$($mdlAcc.Body.current_balance.amount) plan stale=$($stale.Body.is_stale)"

# 7. Reverse: loan back to 1000.00 USD, MDL account gets 4400.00 MDL back
$xRev = Invoke-FlApi POST "/loans/$LOAN_ID/payments/$X_PAY_ID/reverse" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
Start-Sleep -Seconds 5
$loanAfter = Invoke-FlApi GET "/loans/$LOAN_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$mdlAfter = Invoke-FlApi GET "/accounts/$MDL_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"7. reverse=$($xRev.Status) loan_bal=$($loanAfter.Body.current_balance.amount) mdl_bal=$($mdlAfter.Body.current_balance.amount)"
```

</details>

<details>
<summary><strong>Bash / Zsh</strong> (needs <code>curl</code> and <code>jq</code>)</summary>

```bash
# 1. GET /exchange-rates -> direct BNM and ECB rows; an unknown pair -> 422
fl_api GET "/exchange-rates?base_currency=MDL&quote_currency=USD" "$A" "$FAMILY_ID"
R1="mdl_usd=$STATUS provider=$(jq -r .provider <<<"$BODY") derived=$(jq -r .is_derived <<<"$BODY") rate=$(jq -r .rate <<<"$BODY") date=$(jq -r .rate_date <<<"$BODY")"
fl_api GET "/exchange-rates?base_currency=USD&quote_currency=EUR" "$A" "$FAMILY_ID"
R2="usd_eur=$STATUS provider=$(jq -r .provider <<<"$BODY")"
fl_api GET "/exchange-rates?base_currency=USD&quote_currency=AAA" "$A" "$FAMILY_ID"
echo "1. fx $R1 | $R2 | bad_pair=$STATUS $(jq -r .code <<<"$BODY")"

# 2. Credit card with 300.00 spending; credit-card loan registered and linked in one step -> balance derived from the card
TODAY="$(date -u +%Y-%m-%d)"
fl_api POST /accounts "$A" "$FAMILY_ID" '{"name":"Smoke Card","kind":"credit_card","currency":"USD","opening_balance":"0.00","included_in_budget":true}'
S1=$STATUS; CARD_ID="$(jq -r .id <<<"$BODY")"
SPEND="$(jq -nc --arg acc "$CARD_ID" --arg cat "$GROCERIES_ID" --arg key "$(uuid)" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{kind:"expense", amount:{amount:"300.00",currency:"USD"}, source_account_id:$acc, category_id:$cat,
    description:"Card spending", occurred_at:$at, idempotency_key:$key}')"
fl_api POST /transactions "$A" "$FAMILY_ID" "$SPEND"; S2=$STATUS
fl_api GET /loan-kinds "$A" "$FAMILY_ID"
CC_KIND_ID="$(jq -r '.items[] | select(.code=="credit_card" and .is_system) | .id' <<<"$BODY")"
CARD_LOAN="$(jq -nc --arg k "$CC_KIND_ID" --arg card "$CARD_ID" --arg d "$TODAY" \
  '{name:"Smoke Card Loan", loan_kind_id:$k, linked_account_id:$card,
    principal:{amount:"300.00",currency:"USD"}, annual_interest_rate_percent:"24.00",
    monthly_payment:{amount:"50.00",currency:"USD"}, next_payment_date:$d, opened_date:$d}')"
fl_api POST /loans "$A" "$FAMILY_ID" "$CARD_LOAN"; CARD_LOAN_ID="$(jq -r .id <<<"$BODY")"
echo "2. card loan card=$S1 spend=$S2 loan=$STATUS source=$(jq -r .balance_source <<<"$BODY") linked=$([ "$(jq -r .linked_account_id <<<"$BODY")" = "$CARD_ID" ] && echo true || echo false) bal=$(jq -r .current_balance.amount <<<"$BODY")"

# 3. Payment on the linked loan goes into the card (principal only)
CARD_PAY="$(jq -nc --arg acc "$ACC_ID" --arg d "$TODAY" --arg key "$(uuid)" \
  '{amount:{amount:"100.00",currency:"USD"}, principal_portion:{amount:"100.00",currency:"USD"},
    interest_portion:{amount:"0.00",currency:"USD"}, purpose:"extra",
    paid_date:$d, source_account_id:$acc, idempotency_key:$key}')"
fl_api POST "/loans/$CARD_LOAN_ID/payments" "$A" "$FAMILY_ID" "$CARD_PAY"
S=$STATUS; DEST_IS_CARD="$([ "$(jq -r .destination_account_id <<<"$BODY")" = "$CARD_ID" ] && echo true || echo false)"
sleep 5
fl_api GET "/loans/$CARD_LOAN_ID/payments" "$A" "$FAMILY_ID"; LS="$(jq -r '.items[0].ledger_status' <<<"$BODY")"
fl_api GET "/accounts/$CARD_ID" "$A" "$FAMILY_ID"; CB="$(jq -r .current_balance.amount <<<"$BODY")"
fl_api GET "/loans/$CARD_LOAN_ID" "$A" "$FAMILY_ID"; LB="$(jq -r .current_balance.amount <<<"$BODY")"
fl_api GET "/accounts/$ACC_ID" "$A" "$FAMILY_ID"
echo "3. linked pay=$S dest_is_card=$DEST_IS_CARD ledger_status=$LS card_bal=$CB loan_bal=$LB acc_bal=$(jq -r .current_balance.amount <<<"$BODY")"

# 4. Stored plan: generate stores it; GET returns the same plan, not stale
fl_api POST /loans/repayment-plan/generate "$A" "$FAMILY_ID" '{"strategy":"avalanche","extra_budget":{"amount":"100.00","currency":"USD"}}'
S=$STATUS; PLAN_ID="$(jq -r .plan_id <<<"$BODY")"; ST="$(jq -r .is_stale <<<"$BODY")"
fl_api GET "/loans/repayment-plan?strategy=avalanche" "$A" "$FAMILY_ID"
echo "4. stored plan generate=$S stale=$ST get=$STATUS same_plan=$([ "$(jq -r .plan_id <<<"$BODY")" = "$PLAN_ID" ] && echo true || echo false) stale=$(jq -r .is_stale <<<"$BODY")"

# 5. MDL account pays the USD mortgage: source_amount required; with it -> 201
fl_api POST /accounts "$A" "$FAMILY_ID" '{"name":"Smoke Lei","kind":"bank_account","currency":"MDL","opening_balance":"10000.00","included_in_budget":true}'
MDL_ID="$(jq -r .id <<<"$BODY")"
X_BODY="$(jq -nc --arg acc "$MDL_ID" --arg d "$TODAY" --arg key "$(uuid)" \
  '{amount:{amount:"250.00",currency:"USD"}, principal_portion:{amount:"240.00",currency:"USD"},
    interest_portion:{amount:"10.00",currency:"USD"}, purpose:"installment",
    paid_date:$d, source_account_id:$acc, idempotency_key:$key}')"
fl_api POST "/loans/$LOAN_ID/payments" "$A" "$FAMILY_ID" "$X_BODY"; MISSING="$STATUS $(jq -r .code <<<"$BODY")"
X_BODY="$(jq -c --arg key "$(uuid)" '.source_amount={amount:"4400.00",currency:"MDL"} | .idempotency_key=$key' <<<"$X_BODY")"
fl_api POST "/loans/$LOAN_ID/payments" "$A" "$FAMILY_ID" "$X_BODY"; X_PAY_ID="$(jq -r .id <<<"$BODY")"
echo "5. cross-currency missing_source=$MISSING pay=$STATUS source_amount=$(jq -r '.source_amount | "\(.amount) \(.currency)"' <<<"$BODY") loan_bal=$(jq -r .remaining_balance.amount <<<"$BODY")"

# 6. Ledger row: amount = what left the MDL account, destination_amount = loan amount; plan is now stale
sleep 5
fl_api GET "/loans/$LOAN_ID/payments" "$A" "$FAMILY_ID"
X_ITEM="$(jq -c --arg id "$X_PAY_ID" '.items[] | select(.id==$id)' <<<"$BODY")"
fl_api GET "/transactions?kind=loan_payment&limit=10" "$A" "$FAMILY_ID"
X_TX="$(jq -c --arg id "$(jq -r .linked_transaction_id <<<"$X_ITEM")" '.items[] | select(.id==$id)' <<<"$BODY")"
fl_api GET "/accounts/$MDL_ID" "$A" "$FAMILY_ID"; MB="$(jq -r .current_balance.amount <<<"$BODY")"
fl_api GET "/loans/repayment-plan?strategy=avalanche" "$A" "$FAMILY_ID"
echo "6. ledger_status=$(jq -r .ledger_status <<<"$X_ITEM") tx_amount=$(jq -r '.amount | "\(.amount) \(.currency)"' <<<"$X_TX") tx_dest=$(jq -r '.destination_amount | "\(.amount) \(.currency)"' <<<"$X_TX") mdl_bal=$MB plan stale=$(jq -r .is_stale <<<"$BODY")"

# 7. Reverse: loan back to 1000.00 USD, MDL account gets 4400.00 MDL back
fl_api POST "/loans/$LOAN_ID/payments/$X_PAY_ID/reverse" "$A" "$FAMILY_ID"; S=$STATUS
sleep 5
fl_api GET "/loans/$LOAN_ID" "$A" "$FAMILY_ID"; LB="$(jq -r .current_balance.amount <<<"$BODY")"
fl_api GET "/accounts/$MDL_ID" "$A" "$FAMILY_ID"
echo "7. reverse=$S loan_bal=$LB mdl_bal=$(jq -r .current_balance.amount <<<"$BODY")"
```

</details>

Expected lines are listed in [`sprint-5-gate-2-checklist.md` §10](./sprint-5-gate-2-checklist.md#10-smoke-tests). Then confirm no `ERROR` logs in `exchange-rate-fetcher` and an empty fetch DLQ:

```bash
aws logs tail "/aws/lambda/familyledger-exchange-rate-fetcher-${ENV}" --since 30m --region "$REGION"
DLQ_URL="$(aws cloudformation describe-stacks --stack-name "familyledger-services-${ENV}" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='ExchangeRateFetchDeadLetterQueueUrl'].OutputValue" --output text)"
aws sqs get-queue-attributes --queue-url "$DLQ_URL" --attribute-names ApproximateNumberOfMessages --region "$REGION"   # "0"
```

### 2E. Sprint 6: Recurring Payments, Loan-Bound Insurance, Monthly Budget, TDS & Savings Goals

Exercises `recurring_service` (`POST`/`GET /recurring`, `POST /recurring/{id}/records` + idempotent replay + `recurring_events` ledgerization, `422 CANNOT_MUTATE_SOURCED_TRANSACTION` (`LD-49`), `POST /recurring/{id}/records/{record_id}/reverse`, quarterly loan-bound insurance & `GET /loans/{id}.linked_insurance_count`), `budget_service` (`POST /budget/{y}/{m}` draft seeding + replay, `PUT …/envelopes` + TDS, `POST …/approve`, `409 BUDGET_ALREADY_ACTIVE`), `debt_planner_service` TDS default (`extra_budget_source = "budget_active"`, `debt_service_cost`), and `planning_service` (`POST`/`GET /goals`, `POST /goals/{id}/contributions` + replay + `planning_events` ledger transfer, `422 CANNOT_MUTATE_SOURCED_TRANSACTION`, and reversal). Run after §2D in the same shell: reuses `$FAMILY_ID`, `$ACC_ID` (`USD`, balance `900.00` after §2D step 3), `$LOAN_ID` (`Smoke Mortgage`, `USD`, `monthly_payment = 250.00`, balance `1000.00` after §2D step 7), `$GROCERIES_ID`, and `$ALICE_TOKEN` (`$A`).

<details open>
<summary><strong>PowerShell</strong></summary>

```powershell
# 1. Recurring payment + record + ledgerization + sourced-row protection + reversal
$cats = Invoke-FlApi GET "/categories" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$SUBS_ID = ($cats.Body.items | Where-Object { $_.name -eq "Subscriptions" -and $_.is_system }).id
$HOUSING_ID = ($cats.Body.items | Where-Object { $_.name -eq "Housing & Rent" -and $_.is_system }).id
$today = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd")

$rec = Invoke-FlApi POST "/recurring" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    name = "Smoke Internet"; kind = "subscription"; amount = @{ amount = "60.00"; currency = "USD" }
    is_variable_amount = $false; frequency = "monthly"; frequency_config = @{ due_day = 15 }
    payment_account_id = $ACC_ID; category_id = $SUBS_ID
}
$REC_ID = $rec.Body.id
$recPayBody = @{ actual_amount = @{ amount = "60.00"; currency = "USD" }; paid_date = $today; idempotency_key = [guid]::NewGuid().Guid }
$rp1 = Invoke-FlApi POST "/recurring/$REC_ID/records" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $recPayBody
$REC_REC_ID = $rp1.Body.id
$rpReplay = Invoke-FlApi POST "/recurring/$REC_ID/records" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $recPayBody
Start-Sleep -Seconds 5
$recList = Invoke-FlApi GET "/recurring/$REC_ID/records" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$recItem = $recList.Body.items | Where-Object { $_.id -eq $REC_REC_ID }
$accAfterRec = Invoke-FlApi GET "/accounts/$ACC_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$delRecTx = Invoke-FlApi DELETE "/transactions/$($recItem.linked_transaction_id)" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$recRev = Invoke-FlApi POST "/recurring/$REC_ID/records/$REC_REC_ID/reverse" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
Start-Sleep -Seconds 5
$accAfterRecRev = Invoke-FlApi GET "/accounts/$ACC_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"1. recurring=$($rec.Status) share=$($rec.Body.monthly_share.amount) rec=$($rp1.Status)/$($rpReplay.Status) same=$($rp1.Body.id -eq $rpReplay.Body.id) ledger=$($recItem.ledger_status) acc=$($accAfterRec.Body.current_balance.amount) del_tx=$($delRecTx.Status) $($delRecTx.Body.code) rev=$($recRev.Status) acc_restored=$($accAfterRecRev.Body.current_balance.amount)"

# 2. Quarterly loan-bound insurance -> monthly_share=50.00, linked_insurance_count=1, stored plan stale
$ins = Invoke-FlApi POST "/recurring" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    name = "Smoke Mortgage Insurance"; kind = "insurance"; amount = @{ amount = "150.00"; currency = "USD" }
    is_variable_amount = $false; frequency = "quarterly"; frequency_config = @{ due_day = 1; anchor_month = 1 }
    payment_account_id = $ACC_ID; category_id = $HOUSING_ID; linked_loan_id = $LOAN_ID
}
$linkedRecs = Invoke-FlApi GET "/recurring?linked_loan_id=$LOAN_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$loanWithIns = Invoke-FlApi GET "/loans/$LOAN_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$planStale = Invoke-FlApi GET "/loans/repayment-plan?strategy=avalanche" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"2. insurance=$($ins.Status) share=$($ins.Body.monthly_share.amount) linked_list=$($linkedRecs.Body.items.Count) loan_ins_count=$($loanWithIns.Body.linked_insurance_count) plan_stale=$($planStale.Body.is_stale)"

# 3. Monthly budget draft + envelopes + TDS + Owner approval + active edit lock
$nowUtc = (Get-Date).ToUniversalTime()
$YEAR = $nowUtc.Year; $MONTH = $nowUtc.Month
$b1 = Invoke-FlApi POST "/budget/$YEAR/$MONTH" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$b2 = Invoke-FlApi POST "/budget/$YEAR/$MONTH" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$bPut = Invoke-FlApi PUT "/budget/$YEAR/$MONTH/envelopes" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    total_income_expected = @{ amount = "3000.00"; currency = "USD" }
    envelopes = @(
        @{ kind = "committed"; category_id = $SUBS_ID; limit_amount = @{ amount = "60.00"; currency = "USD" }; order_index = 0 },
        @{ kind = "discretionary"; category_id = $GROCERIES_ID; limit_amount = @{ amount = "400.00"; currency = "USD" }; order_index = 1 }
    )
}
$bApp = Invoke-FlApi POST "/budget/$YEAR/$MONTH/approve" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$bLocked = Invoke-FlApi PUT "/budget/$YEAR/$MONTH/envelopes" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    total_income_expected = @{ amount = "3000.00"; currency = "USD" }; envelopes = @()
}
"3. budget create=$($b1.Status)/$($b2.Status) put=$($bPut.Status) tds=$($bPut.Body.true_disposable_surplus.amount) approve=$($bApp.Status) status=$($bApp.Body.status) locked=$($bLocked.Status) $($bLocked.Body.code)"

# 4. Planner defaults extra_budget from active budget TDS and includes insurance in DebtServiceCost
$planTds = Invoke-FlApi POST "/loans/repayment-plan/generate" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{ strategy = "avalanche" }
$loanSum = $planTds.Body.loan_summaries | Where-Object { $_.loan_id -eq $LOAN_ID }
"4. tds_plan=$($planTds.Status) source=$($planTds.Body.extra_budget_source) extra=$($planTds.Body.extra_budget.amount) debt_service_cost=$($loanSum.debt_service_cost.amount)"

# 5. Savings goal + linked vault account + contribution + ledger transfer + sourced-row protection + reversal
$vault = Invoke-FlApi POST "/accounts" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    name = "Smoke Vault"; kind = "bank_account"; currency = "USD"; opening_balance = "0.00"; included_in_budget = $false
}
$VAULT_ID = $vault.Body.id
$targetDate = $nowUtc.AddYears(1).ToString("yyyy-MM-dd")
$goal = Invoke-FlApi POST "/goals" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body @{
    name = "Smoke Emergency"; target_amount = @{ amount = "200.00"; currency = "USD" }
    target_date = $targetDate; linked_account_id = $VAULT_ID
}
$GOAL_ID = $goal.Body.id
$contribBody = @{
    amount = @{ amount = "200.00"; currency = "USD" }; contributed_date = $today
    source_account_id = $ACC_ID; note = "First deposit"; idempotency_key = [guid]::NewGuid().Guid
}
$c1 = Invoke-FlApi POST "/goals/$GOAL_ID/contributions" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $contribBody
$CONTRIB_ID = $c1.Body.id
$cReplay = Invoke-FlApi POST "/goals/$GOAL_ID/contributions" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID -Body $contribBody
$goalAchieved = Invoke-FlApi GET "/goals/$GOAL_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
Start-Sleep -Seconds 5
$cList = Invoke-FlApi GET "/goals/$GOAL_ID/contributions" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$cItem = $cList.Body.items | Where-Object { $_.id -eq $CONTRIB_ID }
$accAfterGoal = Invoke-FlApi GET "/accounts/$ACC_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$vaultAfterGoal = Invoke-FlApi GET "/accounts/$VAULT_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$delGoalTx = Invoke-FlApi DELETE "/transactions/$($cItem.linked_transaction_id)" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$cRev = Invoke-FlApi POST "/goals/$GOAL_ID/contributions/$CONTRIB_ID/reverse" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
Start-Sleep -Seconds 5
$goalRestored = Invoke-FlApi GET "/goals/$GOAL_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$accFinal = Invoke-FlApi GET "/accounts/$ACC_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
$vaultFinal = Invoke-FlApi GET "/accounts/$VAULT_ID" -Token $ALICE_TOKEN -FamilyId $FAMILY_ID
"5. goal=$($goal.Status) contrib=$($c1.Status)/$($cReplay.Status) achieved=$($goalAchieved.Body.status) saved=$($goalAchieved.Body.current_saved.amount) ledger=$($cItem.ledger_status) acc=$($accAfterGoal.Body.current_balance.amount) vault=$($vaultAfterGoal.Body.current_balance.amount) del_tx=$($delGoalTx.Status) $($delGoalTx.Body.code) rev=$($cRev.Status) final_status=$($goalRestored.Body.status) acc_final=$($accFinal.Body.current_balance.amount) vault_final=$($vaultFinal.Body.current_balance.amount)"
```

</details>

<details>
<summary><strong>Bash / Zsh</strong> (needs <code>curl</code> and <code>jq</code>)</summary>

```bash
# 1. Recurring payment + record + ledgerization + sourced-row protection + reversal
fl_api GET /categories "$A" "$FAMILY_ID"
SUBS_ID="$(jq -r '.items[] | select(.name=="Subscriptions" and .is_system) | .id' <<<"$BODY")"
HOUSING_ID="$(jq -r '.items[] | select(.name=="Housing & Rent" and .is_system) | .id' <<<"$BODY")"
TODAY="$(date -u +%Y-%m-%d)"

REC_BODY="$(jq -nc --arg acc "$ACC_ID" --arg cat "$SUBS_ID" \
  '{name:"Smoke Internet", kind:"subscription", amount:{amount:"60.00",currency:"USD"},
    is_variable_amount:false, frequency:"monthly", frequency_config:{due_day:15},
    payment_account_id:$acc, category_id:$cat}')"
fl_api POST /recurring "$A" "$FAMILY_ID" "$REC_BODY"; RS=$STATUS
REC_ID="$(jq -r .id <<<"$BODY")"; RSHARE="$(jq -r .monthly_share.amount <<<"$BODY")"
REC_PAY="$(jq -nc --arg d "$TODAY" --arg k "$(uuid)" '{actual_amount:{amount:"60.00",currency:"USD"}, paid_date:$d, idempotency_key:$k}')"
fl_api POST "/recurring/$REC_ID/records" "$A" "$FAMILY_ID" "$REC_PAY"; RP1=$STATUS; REC_REC_ID="$(jq -r .id <<<"$BODY")"
fl_api POST "/recurring/$REC_ID/records" "$A" "$FAMILY_ID" "$REC_PAY"; RP2=$STATUS; RSAME="$([ "$(jq -r .id <<<"$BODY")" = "$REC_REC_ID" ] && echo true || echo false)"
sleep 5
fl_api GET "/recurring/$REC_ID/records" "$A" "$FAMILY_ID"
REC_ITEM="$(jq -c --arg id "$REC_REC_ID" '.items[] | select(.id==$id)' <<<"$BODY")"
REC_TX="$(jq -r .linked_transaction_id <<<"$REC_ITEM")"
fl_api GET "/accounts/$ACC_ID" "$A" "$FAMILY_ID"; ABAL="$(jq -r .current_balance.amount <<<"$BODY")"
fl_api DELETE "/transactions/$REC_TX" "$A" "$FAMILY_ID"; DEL_S="$STATUS $(jq -r .code <<<"$BODY")"
fl_api POST "/recurring/$REC_ID/records/$REC_REC_ID/reverse" "$A" "$FAMILY_ID"; REV_S=$STATUS
sleep 5
fl_api GET "/accounts/$ACC_ID" "$A" "$FAMILY_ID"
echo "1. recurring=$RS share=$RSHARE rec=$RP1/$RP2 same=$RSAME ledger=$(jq -r .ledger_status <<<"$REC_ITEM") acc=$ABAL del_tx=$DEL_S rev=$REV_S acc_restored=$(jq -r .current_balance.amount <<<"$BODY")"

# 2. Quarterly loan-bound insurance -> monthly_share=50.00, linked_insurance_count=1, stored plan stale
INS_BODY="$(jq -nc --arg acc "$ACC_ID" --arg cat "$HOUSING_ID" --arg loan "$LOAN_ID" \
  '{name:"Smoke Mortgage Insurance", kind:"insurance", amount:{amount:"150.00",currency:"USD"},
    is_variable_amount:false, frequency:"quarterly", frequency_config:{due_day:1,anchor_month:1},
    payment_account_id:$acc, category_id:$cat, linked_loan_id:$loan}')"
fl_api POST /recurring "$A" "$FAMILY_ID" "$INS_BODY"; IS=$STATUS; ISHARE="$(jq -r .monthly_share.amount <<<"$BODY")"
fl_api GET "/recurring?linked_loan_id=$LOAN_ID" "$A" "$FAMILY_ID"; LCNT="$(jq '.items|length' <<<"$BODY")"
fl_api GET "/loans/$LOAN_ID" "$A" "$FAMILY_ID"; LICNT="$(jq .linked_insurance_count <<<"$BODY")"
fl_api GET "/loans/repayment-plan?strategy=avalanche" "$A" "$FAMILY_ID"
echo "2. insurance=$IS share=$ISHARE linked_list=$LCNT loan_ins_count=$LICNT plan_stale=$(jq .is_stale <<<"$BODY")"

# 3. Monthly budget draft + envelopes + TDS + Owner approval + active edit lock
YEAR="$(date -u +%Y)"; MONTH="$(date -u +%-m)"
fl_api POST "/budget/$YEAR/$MONTH" "$A" "$FAMILY_ID"; BS1=$STATUS
fl_api POST "/budget/$YEAR/$MONTH" "$A" "$FAMILY_ID"; BS2=$STATUS
B_PUT="$(jq -nc --arg sub "$SUBS_ID" --arg gro "$GROCERIES_ID" \
  '{total_income_expected:{amount:"3000.00",currency:"USD"},
    envelopes:[
      {kind:"committed", category_id:$sub, limit_amount:{amount:"60.00",currency:"USD"}, order_index:0},
      {kind:"discretionary", category_id:$gro, limit_amount:{amount:"400.00",currency:"USD"}, order_index:1}
    ]}')"
fl_api PUT "/budget/$YEAR/$MONTH/envelopes" "$A" "$FAMILY_ID" "$B_PUT"; BP=$STATUS; TDS="$(jq -r .true_disposable_surplus.amount <<<"$BODY")"
fl_api POST "/budget/$YEAR/$MONTH/approve" "$A" "$FAMILY_ID"; BA=$STATUS; BSTAT="$(jq -r .status <<<"$BODY")"
fl_api PUT "/budget/$YEAR/$MONTH/envelopes" "$A" "$FAMILY_ID" '{"total_income_expected":{"amount":"3000.00","currency":"USD"},"envelopes":[]}'
echo "3. budget create=$BS1/$BS2 put=$BP tds=$TDS approve=$BA status=$BSTAT locked=$STATUS $(jq -r .code <<<"$BODY")"

# 4. Planner defaults extra_budget from active budget TDS and includes insurance in DebtServiceCost
fl_api POST /loans/repayment-plan/generate "$A" "$FAMILY_ID" '{"strategy":"avalanche"}'
DSC="$(jq -r --arg l "$LOAN_ID" '.loan_summaries[] | select(.loan_id==$l) | .debt_service_cost.amount' <<<"$BODY")"
echo "4. tds_plan=$STATUS source=$(jq -r .extra_budget_source <<<"$BODY") extra=$(jq -r .extra_budget.amount <<<"$BODY") debt_service_cost=$DSC"

# 5. Savings goal + linked vault account + contribution + ledger transfer + sourced-row protection + reversal
fl_api POST /accounts "$A" "$FAMILY_ID" '{"name":"Smoke Vault","kind":"bank_account","currency":"USD","opening_balance":"0.00","included_in_budget":false}'
VAULT_ID="$(jq -r .id <<<"$BODY")"
TARGET_DATE="$(date -u -d '+1 year' +%Y-%m-%d 2>/dev/null || date -u -v+1y +%Y-%m-%d)"
GOAL_BODY="$(jq -nc --arg td "$TARGET_DATE" --arg v "$VAULT_ID" \
  '{name:"Smoke Emergency", target_amount:{amount:"200.00",currency:"USD"}, target_date:$td, linked_account_id:$v}')"
fl_api POST /goals "$A" "$FAMILY_ID" "$GOAL_BODY"; GS=$STATUS; GOAL_ID="$(jq -r .id <<<"$BODY")"
CONTRIB_BODY="$(jq -nc --arg acc "$ACC_ID" --arg d "$TODAY" --arg k "$(uuid)" \
  '{amount:{amount:"200.00",currency:"USD"}, contributed_date:$d, source_account_id:$acc, note:"First deposit", idempotency_key:$k}')"
fl_api POST "/goals/$GOAL_ID/contributions" "$A" "$FAMILY_ID" "$CONTRIB_BODY"; CS1=$STATUS; CONTRIB_ID="$(jq -r .id <<<"$BODY")"
fl_api POST "/goals/$GOAL_ID/contributions" "$A" "$FAMILY_ID" "$CONTRIB_BODY"; CS2=$STATUS
fl_api GET "/goals/$GOAL_ID" "$A" "$FAMILY_ID"; AST="$(jq -r .status <<<"$BODY")"; ASAV="$(jq -r .current_saved.amount <<<"$BODY")"
sleep 5
fl_api GET "/goals/$GOAL_ID/contributions" "$A" "$FAMILY_ID"
C_ITEM="$(jq -c --arg id "$CONTRIB_ID" '.items[] | select(.id==$id)' <<<"$BODY")"
GOAL_TX="$(jq -r .linked_transaction_id <<<"$C_ITEM")"
fl_api GET "/accounts/$ACC_ID" "$A" "$FAMILY_ID"; ABAL="$(jq -r .current_balance.amount <<<"$BODY")"
fl_api GET "/accounts/$VAULT_ID" "$A" "$FAMILY_ID"; VBAL="$(jq -r .current_balance.amount <<<"$BODY")"
fl_api DELETE "/transactions/$GOAL_TX" "$A" "$FAMILY_ID"; GDEL="$STATUS $(jq -r .code <<<"$BODY")"
fl_api POST "/goals/$GOAL_ID/contributions/$CONTRIB_ID/reverse" "$A" "$FAMILY_ID"; GREV=$STATUS
sleep 5
fl_api GET "/goals/$GOAL_ID" "$A" "$FAMILY_ID"; FST="$(jq -r .status <<<"$BODY")"
fl_api GET "/accounts/$ACC_ID" "$A" "$FAMILY_ID"; AFIN="$(jq -r .current_balance.amount <<<"$BODY")"
fl_api GET "/accounts/$VAULT_ID" "$A" "$FAMILY_ID"
echo "5. goal=$GS contrib=$CS1/$CS2 achieved=$AST saved=$ASAV ledger=$(jq -r .ledger_status <<<"$C_ITEM") acc=$ABAL vault=$VBAL del_tx=$GDEL rev=$GREV final_status=$FST acc_final=$AFIN vault_final=$(jq -r .current_balance.amount <<<"$BODY")"
```

</details>

Confirm zero `ERROR` entries across the Sprint 6 Lambdas, check empty DLQs, and exercise manual reconciliation sweeps:

```bash
for fn in recurring-service budget-service planning-service recurring-events planning-events; do
  aws logs tail "/aws/lambda/familyledger-${fn}-${ENV}" --since 10m --region "$REGION"
done
for key in RecurringEventsDeadLetterQueueUrl PlanningEventsDeadLetterQueueUrl; do
  DLQ_URL="$(aws cloudformation describe-stacks --stack-name "familyledger-services-${ENV}" --region "$REGION" \
    --query "Stacks[0].Outputs[?OutputKey=='${key}'].OutputValue" --output text)"
  echo "$key -> $(aws sqs get-queue-attributes --queue-url "$DLQ_URL" --attribute-names ApproximateNumberOfMessages --query Attributes.ApproximateNumberOfMessages --output text --region "$REGION")"
done
aws lambda invoke --function-name "familyledger-recurring-events-${ENV}" --region "$REGION" \
  --cli-binary-format raw-in-base64-out --payload '{"job":"reconciliation_sweep"}' /dev/stdout
aws lambda invoke --function-name "familyledger-planning-events-${ENV}" --region "$REGION" \
  --cli-binary-format raw-in-base64-out --payload '{"job":"reconciliation_sweep"}' /dev/stdout
```

---

## 3. Browser checklist and running the SPA locally

### Run the SPA locally against a live `dev` backend (optional)

`services-template.yaml` allows `http://localhost:4200` in CORS when `Environment=dev`, and `template.yaml` defaults the Cognito callbacks to `http://localhost:4200/auth/{callback,logout}`. In your `frontend-web/` clone, fill `src/environments/environment.ts` locally (never commit real values):

```ts
import type { AppConfig } from '../app/core/config/models/app-config';

export const environment: AppConfig = {
  production: false,
  apiUrl: '<API_URL without trailing slash>',
  cognitoDomain: '<COGNITO_DOMAIN>',
  cognitoClientId: '<CLIENT_ID>',
  callbackUrl: 'http://localhost:4200/auth/callback',
  logoutUrl: 'http://localhost:4200/auth/logout',
};
```

Then `pnpm install --frozen-lockfile && pnpm start`, and restore the placeholders afterwards with `git checkout -- src/environments/`.

### Checklist

Use `$CLOUDFRONT_URL` (or `http://localhost:4200`) with two browser profiles: **User A (Owner)** and **User B (Guest)**.

1. **Sign-in and onboarding (A):** open the site → Cognito Hosted UI → sign in → `/onboarding` → create a workspace → land on the workspace overview.
2. **Settings (A):** `/workspace/settings` → change the family name and home display currency → the top-bar currency badge updates immediately.
3. **Invite (A):** *Invite Member* → choose **Guest** (`Owner` must not be offered) → tick custom permissions → submit → copy the `/join?familyId=…&token=…` link.
4. **Join round-trip (B):** open the link in a private window → redirected to sign in → returned to `/join?…` → enter a display name → submit → B lands in the joined workspace.
5. **Members and governance:** as B, `/workspace/members` is read-only (no *Invite*, *Edit Role* or *Remove*). As A, the Owner row shows *Protected (Owner)*; change B's role (the table updates), then remove B. B reloading the workspace sees a clean `403 USER_NOT_IN_FAMILY` card with no raw backend text.
6. **Accounts and ledger (A):** create an account, record an expense, amend it, delete the corrected entry, and confirm the balance matches the API checks in §2.
7. **Debt Planner (Sprint 4):**
   - **A:** `/workspace/loans` → *Register loan* (MDL, due day blank), then open it from its card. The detail page shows the suggested next payment.
   - **A:** *Record payment* → keep the installment split → *Continue* → *Record payment*. The row shows *Pending*, then *In ledger* after a reload. The same entry appears in `/workspace/transactions` with a "Loan payment" badge.
   - **A:** *Reverse* on that row → the balance and next payment date go back. The row is struck through, marked "Reversed", and has no *Reverse* button.
   - **A:** `/workspace/loans/plan` → extra `1000.00` → *Calculate*. Summary, payoff and month tables render, a year row opens to its months, and Avalanche / Snowball switches with the arrow keys.
   - **B** (Guest with `view_loans` only, re-invite if B was removed in step 5): sees loans, detail and planner, but no *Register*, *Edit*, *Delete*, *Record payment* or *Reverse*.
   - **Dialogs:** in every dialog, Tab stays inside it, and Escape closes it and returns focus to the button that opened it.
8. **CloudFront and CSP:** reload directly on `/workspace/members`, `/workspace/loans/plan` and `/join` → HTTP 200 (403/404 fall back to `/index.html`). DevTools Console shows **zero CSP violations** (`script-src 'self'`, `style-src 'self' 'unsafe-inline'`, `connect-src` limited to API Gateway and Cognito). The EN/RU toggle and all four themes in light and dark mode work.
9. **Sprint 5 (U1–U4b):**
   - **A, card linking:** create a credit card account with some spending (or reuse the one from §2D), open a credit-card loan → *Link card* → pick the card → the detail page shows *Linked to …* and *Card debt* "From the card balance". Record a payment: the dialog shows *Card debt after (expected)*. *Unlink card* → the dialog counts the payments made while linked; after unlinking, those rows show *Not reversible after unlink* and no *Reverse*.
   - **A, cross-currency payment:** on a USD loan, *Record payment* from an MDL account → the official rate line "1 USD = … MDL (bnm, date)" appears and fills *Taken from …, MDL*; change that amount and the line switches to "(your bank; official …)". Confirm → the row shows what left the MDL account under the payer.
   - **A, saved plan and chart:** `/workspace/loans/plan` opens on the plan saved earlier ("Calculated …; saved for everyone in the family"). After a payment or a loan change it shows *This plan is out of date* and *Recalculate with …*. The chart *Total debt over time* draws both strategies; focus it, then arrow keys, Home/End and PageUp/PageDown move a month cursor, Escape clears it.
   - **A, form errors:** in *Register loan*, submit with an empty name → the error appears under the field; a screen reader (VoiceOver, NVDA) reads the field as invalid with the message. In *Record payment*, make principal + interest differ from the amount → both fields are reported invalid.
   - **B** (Guest with `view_loans` only): sees the link tag, card debt and the saved plan, but no *Link card*, *Unlink card*, *Record payment* or *Reverse*. *Calculate* and *Recalculate* work for B too (`view_loans` may compute plans).
