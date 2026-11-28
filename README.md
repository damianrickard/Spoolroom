# Spoolroom

Spoolroom is a native SwiftUI filament inventory for Mac, iPhone, and iPad. Track which colors you own, how much filament is left on each roll, and what you used for each print.

## Inventory

- Organize filaments by brand, material, and color. Track individual rolls and their remaining weight.
- On iPhone, choose **Scan spool** to scan a package or type its barcode. Confirm the filament, roll size, and quantity before adding stock. On a repeat scan, **Edit barcode match** lets you change the filament or roll weight for future scans, or forget the match.
- Look up manufacturer photos by material and color for Bambu Lab, SUNLU, Polymaker, Overture, and eSUN. Review the image before attaching it, or supply a product link or your own photo.
- Log print usage in grams, see estimated filament costs, and receive new rolls from your shopping list.
- Work offline, sync through your private iCloud database, and export or restore a JSON backup.

## Build and run

Open `Spoolroom.xcodeproj` in Xcode. Choose **Spoolroom Mac** for macOS 14 or later, or **Spoolroom iOS** for iPhone and iPad running version 17 or later. For iCloud, sign both targets with your Apple Developer team and configure the same CloudKit container on both.

See [setup and signing](SETUP.md) for installation instructions and a two-device sync check.

## Run the tests

From the project directory on a Mac, run `./Tests/run.sh`. The tests exercise inventory and sync behavior with temporary data and an in-memory cloud service.
