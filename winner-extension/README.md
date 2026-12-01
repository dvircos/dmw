# DMW Winner Sync 2.6.0

Captures football markets from Winner across all football leagues, limited to:

- Full-time 1X2 (dedicated match-odds import)
- Handicap
- Over/Under goals
- Both Teams To Score (BTTS)

Other football markets (half-time, corners, exact score, scorers/player props, etc.) are intentionally ignored.

Version 2.6.0 improves team-label normalization for Winner's shortened Hebrew/English team names, serializes Supabase refresh-token rotation shared by 1X2 and additional-market transfers, validates calendar dates, and removes successfully imported matches from the retry queue while retaining only unmatched events.

## Install/update

1. Open chrome://extensions in Chrome.
2. Remove the previous Winner Sync extension (or use Reload after replacing its folder).
3. Extract this folder. Enable Developer mode, choose **Load unpacked** and select the **winner-extension** folder.
4. Sign in to the DMW app once, then open/refresh Winner.

The extension uses the signed-in user's Supabase session. It does not contain a Supabase service-role key. Its refresh token is stored in the browser's extension-local storage so background synchronization can continue while the DMW tab is closed; protect the browser profile and sign out of the app to clear the extension session.