# HouseHippo

A native SwiftUI app for household tasks, meal planning, and groceries on iOS 17+ and macOS 14+.

## Features

- Dashboard with today's tasks, flexible tasks, and completion counts.
- Personal and shared tasks with recurring schedules, completion history, and attached notes.
- Life Management with Waiting For records, dated updates, and flexible task creation.
- Borrowing & Lending grouped by person, with return checkoffs and item history.
- Last Time markers with date-only entries, fuzzy elapsed time, and Shared/Sage/Dan filters.
- Finances for money balances by person, debt balance history, and one-off bills with due dates and paid history.
- Inventory collections with independent fields, CSV import, search, and editable records.
- Notes containing only a flat, plain bullet or numbered list support random picks without replacement within each picker session. After every entry has been drawn, choose Start over to begin another round. Picking keeps every item; change the list by editing and saving the whole note.
- Weekly dinner planning and a categorized grocery checklist.
- Household search across tasks, notes, Life Management, finances, inventory, groceries, and dinners.
- Optional themes (Classic, Soft, Warm, Forest, Lavender) and a Light, Dark, or Match System mode, chosen under **More → Appearance** on iPhone and iPad, or **HouseHippo → Settings… → Appearance** on the Mac. Each device keeps its own choice; Classic with Match System is the default.
- iCloud syncing and household sharing.
- Tasks are filed in Apple Reminders lists, so HouseHippo needs Reminders access on each device to create or edit tasks. Optional two-way syncing with Apple Reminders runs through one configured Mac. Flexible tasks stay in HouseHippo.

## Getting started

Open `HouseHippo.xcodeproj` in Xcode, select the HouseHippo scheme, and choose My Mac or an iPhone simulator.

For your own deployment, configure your development team, bundle identifier, and CloudKit container. Signed builds are required for iCloud features. Allow Reminders access when prompted: the task editor saves only after you choose a writable Reminders list. Keep identifiers and the CloudKit environment consistent across devices.

Household labels filter tasks; they are not privacy boundaries. Household participants can access shared household content, including personally assigned tasks.

## Development

Build without signing:

```sh
xcodebuild -project HouseHippo.xcodeproj -scheme HouseHippo -sdk macosx -derivedDataPath /tmp/HouseHippo-build CODE_SIGNING_ALLOWED=NO build
```

Run the full test suite on macOS with Xcode and Python 3.9+:

```sh
python3 Tests/run_all.py
```

This runs native XCTest model/storage tests, all focused regression scripts, macOS and iOS Simulator builds, and isolated macOS UI tests. Logs, JUnit summaries, coverage, and Xcode result bundles are saved under `TestResults/`. Use `--skip-ui` without an interactive desktop, or `--layer native`, `--layer regression`, `--layer build`, or `--layer ui` for a focused run.

In Xcode, select **HouseHippoTests** or **HouseHippoUITests** and choose **Product → Test** on My Mac. UI tests use a separate offline household and preferences, with Apple sync and notifications disabled. See [the test guide](Tests/README.md) for coverage, isolation, CI, and signed-device integration checks.

Private backups, databases, build archives, and signing credentials are excluded by `.gitignore`.

Tasks with a specific time send a HouseHippo notification at their due time on iPhone/iPad. All-day and flexible tasks stay silent. Delaying a task moves its alert to the delayed time; completing a repeating task schedules its next due alert. Open HouseHippo after updating to refresh scheduled alerts.

Notifications use the **For** assignment: Sage and Dan receive only their own alerts; **Shared** alerts go to both. Set the correct person on each device's Dashboard. New notifications default to that person. Existing shared notifications keep their assignment; edit **For** to make them personal. After updating, open HouseHippo on both iPhones to replace previously queued alerts.

Tasks with an **Every N** interval repeat from completion. For example, completing an every-7-days task on Wednesday makes it due the following Wednesday, even if it was originally due Monday. All-day tasks stay all day. Weekday schedules, fixed monthly schedules, and notifications keep their calendar cadence.

## Open an app from a notification

On your iPhone, create a shortcut in Apple's Shortcuts app with an **Open App** action, choose the app (for example, Fertility Friend), and name the shortcut **Open Fertility Friend**. In HouseHippo's notification details, enter that exact name under **When tapped**, use **Test shortcut**, and save. Tapping the scheduled notification opens HouseHippo, then runs the shortcut. You may need to unlock your phone first.

Leave the name blank for the usual HouseHippo behavior. Shortcuts must exist on each receiving iPhone; if you rename one, update the notification. Shortcuts reports missing shortcuts itself. HouseHippo cannot verify that a named shortcut exists or that its actions succeed.

## Inventory imports

Export a table from Numbers as CSV, then open **Inventory → Import CSV**. The first row must contain unique, nonempty column headings. Review the collection name, fields, and first record, then import. Each import creates a separate collection; it does not merge into an existing one. Comma, semicolon, and tab separators, quoted multiline values, UTF-8, and BOM-marked UTF-16 files are supported. Values remain text so catalog numbers and leading zeros stay intact. Short rows receive empty trailing fields; invalid quoting or excess values cause an error before anything is saved.

Open a collection to search all its fields, add records, or edit existing ones. You can also create an empty collection by entering field names, one per line. Waiting For, Borrowing & Lending, Last Time, and Inventory have separate navigation entries. On iPhone and iPad each appears directly in **More**, along with Search, Budget, Finances, Notes, Checklists, Inbox, and Weekly Review. The bottom bar contains Notifications, Tasks, Dashboard, Meals, and More.

All Life Management records belong to the shared household, including inventory collections and their imported records. Last Time markers can be labeled Shared, Sage, or Dan. Shared markers appear in both personal filters; labels filter the view and do not restrict household access. Older markers default to Shared.

In each inventory collection, **Main title** chooses which field appears as a record’s heading, or **None** shows only labeled fields. This preference is saved with the collection and shared with the household. The Tasks page has an **Everyone / Sage / Dan / Shared** filter, applied to both active and completed/delayed tasks. Waiting For’s **Add record** button opens a title form.

Every page uses the dashboard’s layout: a tinted canvas, white rounded cards, section headers with counts, and grids that add columns as the window widens. Filters sit beside each page’s summary line; add actions live in toolbars. Tasks shows Scheduled (grouped into Overdue, Today, Tomorrow, This week, Later) beside Flexible on wide windows. Waiting For shows records beside the selected record’s timeline on wide windows, with an inline box for new updates. Last Time groups markers by age, oldest first, with a **Today** button that resets a marker after you confirm. Inventory collections open as a table on the Mac and iPad, and as cards on iPhone; double-click a row to edit it. Editing forms use persistent labels, outlined inputs, and a visible focus ring. The dashboard and Mac sidebar keep their existing layout.

**Finances** includes the **Owed** section previously found in Borrowing & Lending. Add dated entries per person: positive amounts mean they owe you, negative amounts mean you owe them. Enter repayments with the opposite sign to keep the full history. Balances use exact cents and show what you are owed, what you owe, and the net total. Expand a person’s entries to edit or delete a mistake; use the copy or share button for an itemized summary. **Import list** accepts `5/9 - Farmer’s Market - +24.30` lines, lets you choose the person and year, then previews the recalculated total before saving. Standalone pasted totals are ignored. Money entries sync with the shared household, like other Life records.

Use **Record payment** on a person’s money card for a partial or full payment. The form starts with the full outstanding amount and previews the remaining balance. Settled people automatically disappear from the money list; **Show settled people** reveals their history. A new charge for that person automatically brings them back.

**Finances** appears in the Mac Life Management sidebar and in **More** on iPhone/iPad. Track tuition, HOA fees, lessons, or other one-off payments with a description, dollar amount, due date, and optional notes. Entries are grouped into Overdue, Due today, Next 7 days, and Later, with outstanding and upcoming totals. Mark a payment paid to hide it from the active list; **Show paid** reveals history and lets you mark it unpaid again. Each entry is independent, so amounts can vary. These records sync with the shared household.


**Debts** in Finances tracks outstanding balances separately from dated one-off bills. Add a debt, then open it to save new balances with optional notes and view its dated balance history. **Mark paid off** records a zero balance and keeps the history; **Show paid-off debts** reveals completed debts. Saving a positive balance reopens a debt. Debt balance changes do not automatically create payments or change pay-period allocations.

### Recurring bills and pay periods

In the dedicated **Budget** tab (Mac sidebar or iPhone/iPad tab bar), keep repeating bills separate from the one-off payment checklist. Recurring bills are assumed paid and have no paid/unpaid status. Add or edit a fixed amount, first occurrence, and monthly or yearly interval. Fixed dates skip months without that day, matching calendar recurrence behavior.

The payday anchor starts at **Friday, November 27, 2026**, repeating every 14 days. Choose another Friday to change it for the household. Each period includes payday Friday through the Thursday before the next payday. Previous/Next browse periods. The budget shows recurring occurrences, unpaid one-off bills due within the period, and their combined total; it does not include earlier overdue one-off bills or paid one-off bills.

To export from Google Calendar on a computer:

1. Open Google Calendar, click the settings gear, and choose **Settings**.
2. Choose **Import & export → Export**.
3. Unzip the downloaded file and find the `.ics` for the bills calendar.
4. In HouseHippo, choose **Import calendar → Choose .ics file**.
5. Review the bills, deselect anything unwanted, enter or confirm each dollar amount, and import.

The import supports fixed-date monthly/yearly series, intervals, end dates/counts, and excluded dates. It preserves titles and descriptions, and proposes an amount only when it finds one unambiguous dollar-prefixed value. Amounts are required before import. Unsupported patterns and series with edited individual occurrences are listed for manual review rather than estimated. Reimporting skips previously imported calendar identities, including deleted bills; it does not update existing bills. This is a file import, not a live Google Calendar connection. Bills and payday settings use the shared household store.

Google’s export instructions: <https://support.google.com/calendar/answer/37111?hl=en>.

Focused validation: `python3 Tests/check_recurring_bills.py`.


### Pay-period budgets and paycheck estimates

In **Budget → Budget settings**, choose a pay-period anchor date and frequency (weekly, every two weeks, or a custom number of days). **Edit budget & paychecks** calculates **income − bills − overdraft − additional debt − investments − savings − extra for next paycheck = free spending**. Overdraft carries forward automatically from saved budgets; turn off **Use automatic overdraft** in the budget editor to enter an adjusted amount. It is included in the total to budget. **Extra for next paycheck** separately reserves money, which the next period can include in income. Existing saved carryover amounts retain that set-aside meaning. Bills include recurring occurrences and every unpaid one-off bill due before the period ends, including overdue bills from earlier periods until marked paid. Monthly bills anchored on the last day of a month default to month-end recurrence (December 31 → January 31 → February 28 or 29); the bill editor can turn this off for fixed-day schedules. Recurring bills remain assumed paid unless you choose **Pay later** beside an occurrence. That releases its allocation in the selected period and carries the missed charge into later pay periods until marked paid, independently of future charges in the series. Budgets stay saved under their original start dates when the interval changes. Set default investments, savings, and additional debt payments in **Budget settings**. Each allocation has its own **Use default** toggle in the pay-period editor. Turn off a toggle to enter an amount for that period. Older saved allocations keep their amounts until you enable the corresponding default. See Flexible pay-period budgets below for spending allowances and dated schedule changes.

Add any number of actual paychecks or other income entries. Alternatively, add Dan or Sage to estimate take-home pay from **hours × hourly rate × take-home percentage**. The editable starting assumptions from the Numbers calculator are Dan: $46.88/hour and 89.574445%; Sage: $50.98/hour and 82.402603%. Hours and actual amounts start blank rather than carrying historical pay into a new period. An actual paycheck can also store hours as a reference. Estimates use a fixed take-home percentage; they do not calculate payroll taxes. Replace estimates with actual take-home amounts when known. Totals sum unrounded estimates before rounding to cents, matching Numbers (so displayed paycheck lines can differ from the total by a cent). Missing income leaves income and free spending unavailable; an explicitly entered zero is valid. Historical rows from the spreadsheet are not automatically imported.


Recurring bills are scoped to **November 1, 2026 through October 31, 2027** (the next November 1 is excluded). Import skips supported series with no occurrences in that window, respecting start dates, end dates, repeat counts, and excluded dates. Previously saved inactive series are automatically omitted from the active list and pay-period totals. They remain archived in storage for duplicate protection; this does not permanently delete records. A series that began years ago remains included if it still has an occurrence in the budget year.


Calendar file reading and parsing run on a cancellable background task, with a progress indicator and a 25 MB file limit. Large previews show 50 bills/messages per page. Saving uses a private Core Data context, checks calendar identities again, commits the selected bills in one transaction, and refreshes the UI once. Recurrence lookup jumps to the requested month for unlimited series and caches displayed pay-period occurrences instead of recalculating on every form update. Finance sheets use grouped, scrollable forms with explicit Mac sizes; input placeholders stay inside the fields, and sheet buttons remain visible while scrolling.

## HomeKit

On iPhone and iPad, open **More → HomeKit** and allow Home access when prompted. HouseHippo opens the home named **Turner** (or the only home); if the account has several homes, pick one from the menu at the top. That choice stays on this device.

- **Scenes** run with one tap. **Evening Lights** and **Lights Off** are listed first and outlined; every other scene from the Home app follows alphabetically. As in the Home app, a scene is filled and marked **Active** while every accessory matches it, so Lights Off shows as active when all its lights are off. An accessory that isn't responding keeps a scene from showing as active. Scenes that only exist inside an automation, and built-in scenes with no actions, are hidden.
- **Climate** shows each sensor's temperature, humidity, air quality, PM2.5 and CO₂ when the sensor reports them. Temperatures follow the device's unit setting.
- **Rooms** lists the lights, outlets, and switches in each Home app room (an outlet or switch set to **Display As: Light** in the Home app counts as a light), with on/off switches, a brightness slider for dimmable lights, and **All on**/**All off** for rooms with more than one light. Accessories that aren't responding say **No Response**.
- **Automations** lists the Home app's automations with their schedule (for example, "Evening Lights · 2 hours before sunset") and whether each is on. They are read-only here; change them in the Home app.

Once Home access is granted, the Dashboard shows a lights card with the Evening Lights and Lights Off buttons, how many lights are on, and the living-room reading (the sensor that reports air quality). The card appears only on devices where the HomeKit page was opened and Home access allowed, so the Dashboard never asks for Home access itself.

HomeKit is not available to native Mac apps, so the Mac app has no HomeKit page. Apple TV and HomePod playback isn't available to other apps through HomeKit; use the Home app or Control Center. Home data is read live from HomeKit and is never written to the household store or backups. Pull down on the HomeKit page to refresh readings.

Validation: `python3 Tests/run_all.py --layer native` covers home choice, scene order, automation schedules, and summaries. Scene runs, switches and sensor readings need a signed build on a device in the home.

## Search

On the Mac, click the magnifying glass beside the HouseHippo name at the top of the sidebar, or press Shift-Command-F. On iPhone and iPad, open **Search** in **More**. One field searches tasks and notifications (including task notes), notebook notes, Waiting For records and their updates, checklists and templates, inbox captures, groceries, planned dinners, Last Time markers, borrowed and lent items, money owed, debts and their balance notes, one-off and recurring bills, and inventory collections and records. Searching ignores case and accents, and every word you type must appear somewhere in the record, so `roof quote` finds a Waiting For record titled "Roof" with an update mentioning a quote.

Results are grouped by type, with title matches first. Completed, resolved, returned, paid, paid-off, inactive, checked-off, and past records stay searchable but rank below active ones and carry a status label. When the match is in longer text, such as a note body or a Waiting For update, the matching line is shown under the title. Use the **Show** menu to see one type, or **Show all** to expand a section. Selecting a task, note, inbox capture, or grocery opens its editor; Waiting For records and inventory collections open directly; other records open their page. Search reads the household store on this device and updates as records change. It uses the same household data as each page, so labels such as Sage or Dan are searchable text, not privacy filters.

Validation: `python3 Tests/run_all.py --layer native` covers matching, ranking, snippets, and the store readers.

## Notes

Open **Notes** in the Mac sidebar or the iPhone/iPad **More** list. Edit notes in one continuous Markdown editor; use **Preview** to view headings and indented bullets. Use `# Heading`, `## Subheading`, and `- Bullet` (indent nested bullets with two spaces). Existing paragraph formatting is converted to Markdown when opened. Notes belong to the shared household and sync through HouseHippo's iCloud store.

On Mac, **Import Apple Notes** reads available notes and shows a selection preview before saving anything. Allow Notes access when macOS prompts. Select the notes you want and choose **Import selected**. This is a one-time copy: future editing happens in HouseHippo. Apple Notes is never modified, and later changes there are not pulled in. Repeating an import skips notes already copied, even if the HouseHippo copy was edited or deleted. Locked/unreadable notes are unavailable; attachments are omitted. Only headings, bullet lists, indentation, and text are retained in the editor; original HTML is retained in storage for recovery. Ordered lists become bullets. Use **Clear notebook… → Clear notebook & allow fresh import** to remove every notebook note for the household and choose a fresh set from Apple Notes. This also removes HouseHippo notebook edits. Task notes are preserved, and Apple Notes stays unchanged. Normal individual deletion still prevents accidental reimport; clearing the notebook explicitly starts a fresh import generation.

Validation: `python3 Tests/check_notes.py` and `python3 Tests/check_storage.py`.

Flexible tasks can be moved to Waiting For using **Convert to Waiting For** in the task editor or the task’s context menu on Tasks and Dashboard. The title becomes the record title and task notes become its first update. The original task leaves the task lists.

Task context menus offer **Move to tomorrow** and, for scheduled repeating tasks, **Move to next repeat**. These postpone the task without marking it complete or adding completion history. The next-repeat action skips to the next scheduled occurrence after today/current due date and preserves the repeat pattern. Date moves (including **Move back to today**) sync to Apple Reminders through the configured sync Mac. Flexible tasks continue to stay in HouseHippo.

### Customize the Dashboard

Tap the **Customize Dashboard** button (sliders icon) at the top of the Dashboard. Turn sections off to hide them, drag them into a new order, or choose **Reset to default**. Sections are Quick Capture, HomeKit (iPhone and iPad), Today's Calendars, Tonight's Dinner, Follow-ups, Today's Tasks, and Flexible Tasks. The greeting, person picker, Add task, Inbox, and Weekly review always stay at the top. Today's Calendars and Tonight's Dinner share a row on wide windows when they're next to each other. HomeKit and Follow-ups only appear when they have something to show. The layout is saved on each device, like the theme, and isn't shared with the household.

### Dashboard calendars

The Dashboard shows today's events for Sage and Dan together, independently of the task profile. Open the iCloud status on the Dashboard, then **Connections → Calendars**, connect Apple Calendar, and choose one calendar per person. Google calendars work when they are already added to Apple Calendar. Calendar choices, account names, and event data stay on this device and are not written to the household store. Each device chooses its own calendars, so names can differ between accounts. Existing local selections are preserved; old shared selections are ignored.

Tasks, Dashboard, and Last Time support personal views. Finances, Borrowing & Lending, Waiting For, Notes, Inventory, Meals, and Groceries use the shared household iCloud store without filtering by the selected person. Both accounts must join the same household for cross-account syncing.

Calendar events are display-only: HouseHippo has no event creation, editing, deletion, or RSVP actions. Apple requires **Full Access** permission to read events, even for a display-only integration. HouseHippo queries only the selected calendars for the current local day on Dashboard and the seven days starting tomorrow in Weekly Review; events are read directly from Apple Calendar and are not copied into the household database. All-day and overlapping multi-day events are included. A missing calendar shows an unavailable message rather than substituting another calendar. Changes refresh automatically while the Dashboard is open and when returning to the app.

To verify on signed devices, select an Apple calendar and a Google calendar, check timed/all-day/recurring/overnight events against Apple Calendar, and confirm an event in a third calendar stays hidden. Check permission denial/revocation, unavailable selected calendars, switching the task profile, and local-day rollover. These checks need real calendar accounts and are not covered by automated builds.

If the Dashboard says **No events today** while Apple Calendar shows events, open **Connections → Calendars**, choose the calendar containing those events on this device, then use **Refresh calendars**. These changes do not affect another device's selections.


Waiting For records offer **Mark resolved** in Record options. Resolved records disappear from the active list while retaining their updates. Enable **Show resolved** to view them and use **Reopen** to bring one back.


### Follow-ups and reusable checklists

Waiting For records support an optional **Schedule a follow-up** date when creating or opening a record. Due and overdue follow-ups appear on the Dashboard; open one to add updates, change or clear the date, or mark it resolved. Resolved and deleted records do not appear in follow-ups. Dates are day-based and do not schedule notifications.

Open **Checklists** in the Mac Life Management sidebar or the iPhone/iPad **More** list. Use **Add template**, enter a name and one item per line, then save. **Start checklist** creates a fresh, independent copy with every item unchecked. Check items off in the Checklists section; completed copies are hidden unless **Show completed** is enabled. Editing or deleting a template preserves existing copies and their progress. Templates and checklists use the shared household store and are included in backups.


### Inbox and weekly review

Use **Quick capture** on the Dashboard or in **Inbox** to save text without choosing a destination. Inbox is shared with the household and lists oldest captures first. Choose **Sort or edit** to revise the text, keep it in the inbox, or move it to a flexible task, notebook note, grocery item, or Waiting For record. Task assignment is selectable; new tasks have no due date. The first line becomes a task/note/Waiting For title, with longer text preserved in task notes, note content, or the first Waiting For update. Grocery conversion creates one item containing the full text. Conversion saves the destination and removes the capture from the active inbox together; failures leave the capture available. Processed and deleted captures cannot be restored by a stale editor. Captures are included in household backups.

**Weekly Review** gathers overdue tasks for everyone, unpaid one-off bills overdue or due in the next seven calendar days (today plus six), recurring bills scheduled in that window, Waiting For records needing attention, outstanding borrowed/lent items, and unplanned dinners for the next seven calendar days starting tomorrow. A Waiting For record needs attention when its follow-up is due, or—without a follow-up date—its latest update is at least seven calendar days old. A future follow-up date takes precedence over inactivity. Borrowed/lent items have no assumed return deadline. Recurring bills remain assumed paid, matching Budget. Open entries to manage them; **Plan meals** opens the meal-planning week containing the first displayed day. Review updates as household data changes, with a manual Refresh button as well.

Find Inbox and Weekly Review in the Mac Life Management sidebar, the mobile **More** list, or Dashboard links.


Weekly Review also shows **Next Week's Calendars**, grouped into Sage and Dan. Its date range is the next seven calendar days starting tomorrow, so a Sunday-night review covers Monday–Sunday. Dates, times, all-day events, and overlapping multi-day events are shown; canceled events and travel-time/travel-back entries are omitted as on Dashboard. Use **Calendars** in the review to connect or choose each person's calendar. These are the same device-local selections used on Dashboard. Events refresh while the review is open, when returning to the app, on calendar changes, and with the review's Refresh button. Calendar events remain read-only and are not copied into the household store.

In Meals, add several groceries at once by separating them with commas, for example `apples, milk, 2 lb potatoes`. Each becomes a separate item with its own suggested category. Extra spaces and empty entries are ignored.

## Household configuration

Open **HouseHippo → Settings… → Household Settings** on Mac, or **More → Settings → Household Settings** on mobile to configure the two household member names, work-list name and nonworking weekdays. Names update labels without changing saved member identities or task assignments. Settings sync with household data and travel in backups; the selected device person and Calendar selections stay local.

Existing installations retain the Sage/Dan names, paycheck assumptions, $25 investment default, November 2026–October 2027 budget window, Work-list weekend deferrals and older task conventions. New empty households use neutral member names, blank hourly rates, zero default investment and the current calendar year as their budget window. Change the window as needed; bills outside it stay saved. Midnight-as-all-day and legacy import list rules can be configured separately. Under **Budget → Budget settings**, configure pay-period length and payday, default hourly rates and take-home percentages, default investment, savings, and additional debt allocations, and the recurring-bill budget window. Choose **Save budget defaults** to save the estimate and budget fields. The app currently supports two named members plus Shared and US-dollar amounts.

### Flexible pay-period budgets

In Budget, choose **Pay later** beside a recurring, one-off, or carried bill to leave it unpaid and release its allocation for the selected period. This works in future and current periods; **Budget this bill** reverses the choice. Deferred bills remain due in subsequent periods.

**Edit budget & paychecks → Extra free spending** adds an allowance even if the budget has no money left. The allowance is treated as borrowed spending: a $50 shortfall plus a $75 allowance carries $125 into the next period. **Use automatic overdraft** carries forward shortfalls from saved budgets; switch it off to enter an adjusted amount, including zero. Saved bill totals preserve historical shortfalls after bills are paid or edited. Enter income to calculate the full shortfall; an allowance can be saved before income is known.

To change jobs/pay frequency, open **Budget → Budget settings**, choose the length and **New schedule starts** date, then **Save schedule change**. The previous schedule remains in effect until that date. A date between existing paydays shortens the preceding period. Changes can be replaced by saving a new length for the same start date. Saved budgets remain keyed to their original start dates.
