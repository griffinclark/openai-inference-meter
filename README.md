# OpenAI Inference Meter

<img src="Assets/app-icon.png" width="96" alt="OpenAI Inference Meter icon">

See today's reported OpenAI inference costs in your Mac menu bar, for example `OpenAI $12.42`. Click the meter for daily, weekly, and month-to-date totals and a breakdown by billing line item. The layout follows [GCP Billing Meter](https://github.com/gclark-haven/gcp-billing-meter).

<img src="Assets/sample-popover.png" width="402" alt="OpenAI Inference Meter showing sample totals and model billing line items">

## Install

Requires macOS 14 or later and Xcode Command Line Tools with Swift 6. Run `xcode-select --install` if you need the tools.

```sh
git clone https://github.com/griffinclark/openai-inference-meter.git
cd openai-inference-meter
mkdir -p "$HOME/Applications"
zsh build.sh "$HOME/Applications/OpenAI Inference Meter.app"
open "$HOME/Applications/OpenAI Inference Meter.app"
```

For a build that runs on both Apple silicon and Intel, prefix the build command with `OPENAI_INFERENCE_METER_UNIVERSAL=1`. The build is ad hoc signed. To update an existing installation, quit the app, build to a fresh destination, and replace the old bundle with the new one. macOS may prompt for Keychain access after you replace the executable.

## Connect OpenAI billing

1. Open the [OpenAI Admin API keys page](https://platform.openai.com/settings/organization/admin-keys) for the API organization you want to track. An organization owner can create a dedicated Admin API key for the meter.
2. Click **OpenAI —** in the menu bar, then **Set Up Billing Source**. Paste the key into **Admin API key**. Leave **Project ID** blank for organization-wide costs, or enter a `proj_…` ID.
3. Click **Save**. The meter checks that the new key can read costs before saving it. When OpenAI denies billing access, the meter links to the Admin API keys page and lets you replace the key. To start the meter at login, choose **Open at Login** in the options menu.

The app stores the key in macOS Keychain and sends it to `https://api.openai.com/v1/organization/costs` on launch, about every 30 minutes while running, and on manual refresh. It makes only billing GET requests and keeps the returned data in memory. **Disconnect…** removes the saved key from this Mac. You can revoke the key in the OpenAI platform.

## Read the totals

- **Today** and **This week** use UTC dates. The week starts on Monday. **Billing period** shows the current UTC calendar month to date.
- **Inference** includes recognized model-usage line items from the [OpenAI Costs API](https://developers.openai.com/api/reference/resources/admin/subresources/organization/subresources/usage/methods/costs). OpenAI returns line-item names without an inference category. Choose **All API charges** in Settings to see every returned charge, including service fees and unrecognized line items. ChatGPT and Codex subscription charges are outside this API.
- Totals are grouped by currency. An em dash means there are no reported charges for the selected range and scope yet, or data is still loading.
- OpenAI can report costs after usage. **Checked** is the time of the most recent successful fetch.

## Run the checks

```sh
mkdir -p .build
swiftc -swift-version 6 -warnings-as-errors -parse-as-library \
  Sources/Costs.swift Sources/CostsClient.swift Sources/CredentialStore.swift \
  Sources/MeterModel.swift Tests/CostChecks.swift -o .build/cost-checks
.build/cost-checks
```

The checks and screenshot use synthetic data. The key replacement check uses a temporary Keychain entry.
