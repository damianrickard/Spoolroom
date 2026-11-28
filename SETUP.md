# Spoolroom for iPhone, iPad and Mac

Open **Spoolroom.xcodeproj** in Xcode. The project includes two native SwiftUI apps that use the same inventory format. The phone and tablet app requires iOS or iPadOS 17 or later. The Mac app requires macOS 14 or later.

## Sign and install

1. In Xcode, select the project and the **Spoolroom iOS** target. In **Signing & Capabilities**, select your Apple Developer Program team with automatic signing enabled. Select the same team for **Spoolroom Mac**. CloudKit requires a team that can provision the iCloud capability.
2. In both targets’ **iCloud** capability, select **CloudKit** and the same container. The project uses `iCloud.com.damianrickard.spoolroom`. If your team needs a different identifier, update the project-level **SPOOLROOM_CONTAINER_ID** build setting and associate that container with both targets. Xcode handles provisioning for a team with the required permissions.
3. Choose the **Spoolroom iOS** scheme, select your connected iPhone or iPad, and click **Run**. Approve any device pairing or Developer Mode prompts. Choose **Spoolroom Mac**, select **My Mac**, and click **Run** to launch the matching Mac build.

[Apple’s CloudKit signing and container setup](https://developer.apple.com/documentation/cloudkit/enabling-cloudkit-in-your-app)

Once both targets are signed, you can also install the apps from Terminal. Connect and unlock the iPhone, then run `./Scripts/deploy.sh "Your iPhone name"` from the project directory. This builds both Debug targets, checks their CloudKit entitlements, installs the Mac app in Applications, and verifies the installed iPhone build number.

## Connect your existing inventory

On your Mac, use **Data & backups → Sync with iCloud**. The Mac target uses the same local inventory as the previous standalone app. On your iPhone or iPad, open **Settings → Sync with iCloud**. Both devices need the same iCloud account, container, and CloudKit environment. When developing on your own devices, run both schemes from Xcode using Debug.

Inventory, individual rolls, remaining weights, photos, shopping quantities, and usage history sync. Each app saves locally first. It checks iCloud when opened, after edits, and periodically while active. Use **Sync now** to check immediately. To check the connection, add one roll on the Mac, wait for the sync status, open the phone app, and log a small print against that roll. The new print and remaining weight should then appear on the Mac.

If two offline edits affect different items or record separate prints, Spoolroom attempts to combine them. When changes cannot be reconciled, review the sync status and choose which entire inventory to keep. The app saves JSON recovery copies before applying that decision. **Data & backups** on the Mac and **Settings** on iOS also let you export a full JSON backup at any time.

## Distribution

Debug builds use the development CloudKit environment by default. Before a production release, exercise sync once in development to create the schema, then deploy its record type and fields to production in CloudKit Console. Development and production hold separate data.

[Apple’s CloudKit schema deployment guide](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema)

Build 4 stores barcode matches in the `barcodeLinks` asset field on `SpoolroomInventory`. When preparing a production release, sync one linked barcode in development and include that field in the schema deployment. This keeps barcode matches available when an older Mac client updates stock.

## Verify sync behavior locally

Run `./Tests/run.sh` in Terminal from the project folder. The tests use temporary inventory files and an in-memory CloudKit substitute. They cover concurrent print usage, conflict resolution, account switching, and interrupted saves.
