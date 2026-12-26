# Store release 2.0.0 (build 26)

Everything to paste, upload and answer for this update. Written 2026-12-26.

## Where things are

| What | Google Play | App Store |
|---|---|---|
| Texts, English | `android/fastlane/metadata/android/en-US/` | `ios/fastlane/metadata/en-US/` |
| Texts, Arabic | `android/fastlane/metadata/android/ar/` | `ios/fastlane/metadata/ar-SA/` |
| What's new | `changelogs/26.txt` in each language | `release_notes.txt` in each language |
| Screenshots | `images/phoneScreenshots/` in each language, 1080 x 1920 | `ios/fastlane/screenshots/en-US` and `ar-SA`, 1320 x 2868 |
| Banner | `images/featureGraphic.png` in each language, 1024 x 500 | not used |

- The iOS workflow uploads the App Store texts itself. It does not upload screenshots: add those in App Store Connect before submitting.
- Google Play texts and pictures are added by hand in the Play Console (Grow users, Store listing).
- The app is for iPhone only, so iPad screenshots are not required.

## Before building

1. Build again. An app bundle made before the WorkManager fix of 2026-12-26 crashes when it opens.
2. Put the bundle in Internal testing first, install it from Google Play, open it and recite. That is the only proof that the main model accepts Google Play's signature.
3. Then promote the same bundle to Production, with a staged rollout (for example 20%).

## Google Play: Data safety

The published answers must match the new features. Quran Lab publishes what to declare for its software at sdk.quranlab.ai/privacy ("For your store listing").

- Does the app collect or share user data: **Yes**
- Is all data encrypted in transit: **Yes**
- Account creation: **the app has no accounts**

| Data type | Collected | Shared | Required or optional | Purpose |
|---|---|---|---|---|
| App activity: app interactions | Yes | No | Required | Analytics |
| App info and performance: diagnostics | Yes | No | Required | Analytics |
| Device or other IDs (keys that open the model) | Yes | No | Required | App functionality; fraud prevention, security |
| Audio: voice or sound recordings | Yes | Yes, Quran Lab | Optional, only after consent | See below |

Audio has two causes: recordings that a person agrees to share with Quran Lab, to improve its free models (they can delete them), and the live voice in a meeting, which goes to the people in it and is not recorded. Choose "App functionality" for meetings, and for the recordings the purpose in the form that is closest to improving the model.

## Google Play: other forms to check

- **Content rating**: do the questionnaire again. People can talk to each other by voice in a meeting, so the question about users interacting is **Yes**. No location sharing, no purchases.
- **Target audience**: the privacy policy says the app is not for children under 13. Choose 13 and over, so that both agree.
- **Foreground service**: nothing to declare. Those permissions are switched off in the manifest of this version, so do not promise listening or meetings with the screen off.
- **Ads**: No. **App access**: everything is available without an account.

## App Store: App Privacy

"Data Not Collected" is no longer correct. Nothing is linked to the person and nothing is used for tracking.

| Data type | Purpose |
|---|---|
| Usage Data: product interaction | Analytics |
| Diagnostics: crash, performance and other diagnostic data | Analytics |
| Audio Data (only recordings the person agreed to share) | Improving Quran Lab's models: choose the closest purpose |

## App Store: other answers

- **Age rating**: answer the questionnaire again and say that people can communicate by voice in meetings.
- **Review notes**: `review_information/notes.txt` now explains the meetings, the second model and what is sent. The old notes said that audio is never transmitted.
- **Content rights**: the workflow answers that the app has no third-party content, but it has the recitation of Al-Husary, the King Fahd Complex font and Quran Lab's model. The owner should decide this answer (`content_rights_contains_third_party_content` in `ios/fastlane/Fastfile`).
- **Camera text**: `NSCameraUsageDescription` says the camera is for video in recitation circles, but meetings have no video. A true text avoids a question from the reviewer.

## Links to enter

- Privacy policy: https://iam-muslim.github.io/ListenToQuran/privacy-policy.html (dated 2026-12-23, already covers meetings and Quran Lab)
- Support: https://github.com/Recite-Quran/Natlu/issues

## Store limits used

Google Play: title 30, short description 80, description 4000, what's new 500 characters. App Store: name 30, subtitle 30, promotional text 170, keywords 100, description 4000.
