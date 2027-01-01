# E-Ink UX Design Rules

**Research synthesis and application-development rulebook**  
**As of:** 28 December 2026 · **Scope:** reflective electrophoretic displays (e-readers, e-ink phones/tablets, e-paper monitors and embedded panels). Written for Android, iOS, desktop, web/PWA, and embedded app teams.

E-ink is not a slower LCD. It is a **reflective, bistable, refresh-constrained** display. This rulebook turns the strongest current research and platform guidance into 34 concrete rules, then explains the evidence and its limits.

---

## The 10 rules to remember

1. **Test on the actual e-ink hardware.** LCD previews hide latency, ghosting, and contrast failures.
2. **Design in pure black and white first.** Color and gray are enhancements, not load-bearing structure.
3. **Show the controls.** Hidden gestures are secondary at best.
4. **Acknowledge every input immediately and persistently** through static state changes, not animation.
5. **Paginate or chunk content.** Avoid long fluid scrolls and kinetic scrolling.
6. **Keep layout geometry fixed and redraw only what changed.**
7. **Schedule full refreshes at natural breaks.** Do not let ghosting pile up; do not flash mid-task.
8. **Use true black/white, outlines, weight, shape, and labels.** No shadows, alpha, gradients, or color-only meaning.
9. **Make targets large, support hardware keys and remotes, and cut typing/precision drag.**
10. **Meet accessibility floors and test in sunlight, dim light, cold, and 200% text.**

---

## Why e-ink behaves differently

| Physical fact | What it means for UX |
|---|---|
| **Reflective and bistable.** The display uses ambient light and holds its image without power; display power is consumed when refreshing. Current monochrome Carta 1300 modules are 300 PPI with 16 gray levels. | Black-on-white is the natural baseline. Bright light helps; dim light needs front light. Every refresh has a real energy and time cost, so static screens are a feature. |
| **Refresh is stateful and visible.** A full refresh drives particles through a reset cycle and flashes; a partial refresh is faster but leaves residue that accumulates as ghosting. Particle speed changes with temperature. | You must budget refreshes, keep layouts stable, and clean up ghosting deliberately. Raw embedded-panel docs describe roughly 2–4 s full refreshes on black/white panels (10–30 s on some 3+ color panels) and sub-second partial refreshes; commercial e-readers use optimized controllers and are faster, so treat these as examples, not universal SLAs. |
| **Palette and color are constrained.** Color e-paper uses a color filter or multilayer structure that lowers contrast and effective color resolution compared with monochrome text. As of late 2026, even the newest Kaleido 4 is still a 4,096-color, vendor-claimed 18 fps panel, not an OLED. | Design so meaning survives grayscale. Color can support hierarchy only after the monochrome hierarchy already works. |

---

## The 34 rules

### A. Process and product decisions

**R1. Design and test on the actual e-ink hardware.**  
Verify on the panel class you support: monochrome (e.g., Carta 1300, 300 PPI, 16 gray levels) and color e-paper if offered, with front light on and off, in sunlight and dim light, from a cold start, at 200% text, with long documents and hardware keys. Emulators and LCD previews cannot show ghosting, refresh flash, or real contrast. E Ink publishes separate UI, PWA, and waveform guides for apps on e-paper tablets, and the CHI 2026 design system was refined through device testing. *(Sources: [1], [13], [17], [18], [22])*

**R2. Design monochrome-first; treat color as progressive enhancement.**  
If hierarchy, status, or brand falls apart in pure black and white, it will fail on monochrome e-readers and may still fail on color e-paper. Ship a black-and-white default theme; make color optional and verify it on the target color panel. Kaleido 4 (announced 15 October 2026) improves color—vendor claims versus Kaleido 3 include doubled color gamut volume (more than 40K), +15% white reflectance, and +50% contrast—but it is still limited to 4,096 colors and lower color resolution than black-and-white text. Most color e-readers in 2026 still use Kaleido 3. *(Sources: [1], [11], [12])*

**R3. If your app also runs on LCD/OLED, ship an explicit e-ink mode.**  
Offer a user switch or device profile that removes animation, replaces shadows with 1 px contrast borders, simplifies color to monochrome, and prefers paginated layouts. Do not rely solely on OS detection. Mudita Mindful Design targets e-ink natively, Readest exposes a user-toggleable Eink mode, and E Ink's developer guidance treats e-paper optimization as a separate target with its own UI and PWA guidance. *(Sources: [1], [2], [18], [22])*

**R4. Cut non-essential live updates, notifications, and chrome.**  
Every refresh costs display power and time and risks ghosting; holding a static image consumes no display power. Remove live clocks, tickers, auto-carousels, animated badges, live search suggestions, and continuous sync indicators. Prefer calm defaults: content first, few status icons, no interruptions during focused tasks or reading. *(Sources: [1], [2], [8], [9], [17])*

**R5. Set a refresh and ghosting budget for each screen and flow.**  
Decide which regions may update partially (one selection, one field, a page number), which actions trigger a full reset, and how many partial updates are allowed before cleanup. Raw embedded-panel guidance suggests a full refresh every 5–10 partial updates or roughly hourly, but panel controllers differ; measure on your target. Count full-screen refreshes per task and remove any that the task does not need. *(Sources: [1], [9], [14])*

**R6. Measure e-ink-specific UX, not frame rate.**  
Track task success and time, repeated taps, mistaken controls, accidental activations, ghosting complaints, hesitation, and full-refresh count. The CHI 2026 exploratory study (N=24) logged 143 usability issues and found that slow feedback led users to doubt whether taps registered and to tap again. FPS and synthetic latency dashboards will miss those failures. *(Sources: [1], [3], [7], [17])*

### B. Visual design and typography

**R7. Build hierarchy with true black and white, weight, shape, outlines, spacing, and labels—not subtle tone.**  
Default to black on white. For secondary content, prefer size, weight, placement, and structural cues over light-gray text or faint outlines. WCAG 2.2 AA requires at least 4.5:1 for normal text and 3:1 for large text; aim for at least 3:1 for icons, borders, and control boundaries too. These are floors, not comfort targets. *(Sources: [1], [3], [10])*

**R8. Use patterns, dithering, or dotted/lined borders instead of uniform gray fills; avoid alpha, shadows, blur, gradients, and faux 3D.**  
The CHI 2026 system uses raster/dotted patterns to simulate gray while staying in true black and white, and explicitly avoids mainstream shadow-and-transparency styling. Onyx's developer guidance says not to place transparent layers over text or images. Readest's e-ink mode converts soft shadows into flat 1 px contrast borders. These effects render poorly, add visual noise, and complicate redraws. *(Sources: [1], [3], [18])*

**R9. Avoid large solid black regions; prefer outlines and light fills—and do not assume dark mode helps.**  
Large dark fields draw more power during refresh, worsen ghosting, and can slow perceived updates. Reserve solid black fills for genuinely primary controls where the usability gain outweighs the cost. Treat a dark theme as a separate design: default to black-on-white, test any inverted theme for ghosting and contrast, and do not promise power savings. *(Sources: [1], [2])*

**R10. Treat color e-paper as a secondary channel: never color-only, and test on the actual color panel.**  
Color EPDs are muted and lower-contrast than emissive displays, and plain text can look darker or muddier than on monochrome e-paper. Encode status with icon + text + shape; verify 4.5:1/3:1 contrast on the panel under different lighting; test a Kaleido 3-era device and a Kaleido 4 device if you claim color support. *(Sources: [1], [10], [11], [12])*

**R11. Set type with a readable floor, sturdy weight, and user control.**  
Onyx's guidance sets a 14 sp minimum and recommends bold weights for embedded fonts; treat 14 sp as a floor, not a comfortable body size for long reading. Prefer a high-legibility face with stronger strokes, and avoid hairline or thin faces at small sizes. Support at least 200% text scaling with reflow, plus user-adjustable size, line spacing, and margins for reading, with no clipped or overlapping text. *(Sources: [3], [7], [10], [17])*

**R12. Pair every icon with a label and give icons distinct shapes.**  
In true black and white, shape, size, placement, and labels carry all meaning. CHI 2026 observed users confusing icons despite labels and misreading a chevron in a date selector as "back". Avoid icon-only primary actions; test comprehension with color and hover cues removed. *(Sources: [1])*

**R13. Use static, non-blinking text and restrained status indicators.**  
Disable blinking carets and auto-updating counters or status clocks; prefer a static insertion indicator, or only blink briefly in response to input if unavoidable. Limit status icons to those that provide consistently useful information, and keep persistent chrome in fixed positions. *(Sources: [1], [2])*

### C. Interaction, feedback, and refresh

**R14. Make every action visible; hidden gestures are secondary only.**  
Keep buttons, arrows, scrollbars, clear/close controls, and tab indicators visible. Provide on-screen alternatives to swipe, long-press, double-tap, and drag. Delayed feedback makes hidden gestures hard to learn and trust; visible controls preserve discoverability and accessibility. Pearson et al. made this case in 2010, and CHI 2026 confirms it for modern e-paper phones. *(Sources: [1], [7], [17])*

**R15. Acknowledge input immediately and persistently.**  
Every tap should produce a visible static state change: pressed/selected row, "Saving…", "Queued", check icon, changed label, or a persistent snackbar with Undo. Delayed execution alone is not enough—CHI 2026 found users doubted whether delayed actions registered and tapped again. Place feedback near the control or in a fixed, high-contrast bar, and leave it on screen long enough to read. *(Sources: [1])*

**R16. Remove animation and kinetic effects; use static sequential states.**  
No fades, slides, ripples, spinners, smooth scrolling, parallax, drag-and-drop, carousels, or animated progress bars. Replace them with instant swaps, static step/progress text, and clearly structured before/after screens. If an animation is genuinely required for comprehension, keep it short, rare, and accept an explicit ghosting and battery trade-off. *(Sources: [1], [2], [3], [17], [18])*

**R17. Replace long fluid scrolling with pagination or chunked scrolling.**  
Long kinetic scrolls force repeated refreshes and ghosting; use page-at-a-time views, step arrows, and explicit "load next chunk" boundaries. Do not overstate the comprehension benefit: a 2025 phone study (N=100) found no significant comprehension, duration, or workload difference between pagination and scrolling, while a 2026 meta-analysis found a paper advantage only when scrolling was required. Paginate for refresh predictability and stable layout, not as a proven comprehension booster. *(Sources: [1], [3], [4], [6], [7], [17])*

**R18. Batch and localize redraws.**  
Update only the changed region; align elements to the panel's refresh boundaries where the platform supports it; keep navigation bars, headers, and list-row geometry fixed. Use consistent row heights, avoid layout shifts, and keep clock/status changes minimal. Batch adjacent changes into one refresh rather than firing several. *(Sources: [1], [9], [14])*

**R19. Spend full refreshes deliberately.**  
A full refresh resets particles, clears ghosting, and visibly flashes; a partial refresh is faster but leaves residue. Schedule full refreshes at natural breaks—initial paint, major screen change, after closing an overlay, before a new reading page, or after a defined count of partial updates. Never place a full-screen flash in the middle of continuous reading or typing, and do not let ghosting accumulate just to avoid flashes. *(Sources: [1], [9], [14])*

**R20. Make touch targets large, separated, and labeled.**  
WCAG 2.2 AA sets a 24×24 CSS px floor (or equivalent spacing); on e-ink, use 48 dp or 48 CSS px or larger for primary controls, with generous spacing and edge margins. Onyx guidance calls for 36×36 dp button icons in the central area and 48×48 dp at the edges; CHI 2026 components use touch areas larger than their visible icons. Avoid tiny close/clear targets: if you need a small glyph, wrap it in a larger hit area. *(Sources: [1], [3], [10])*

**R21. Support hardware keys, keyboards, and page-turn remotes.**  
Map arrows, Page Up/Down, Space, volume keys, and remote buttons to primary navigation (next/previous page, scroll, select, back), keep mappings consistent, and make them discoverable. Dedicated physical controls are faster and more comfortable than touch on e-ink; Amazon's 2026 Kindle Click Bluetooth page-turn remote shows continuing demand for physical page turning. Keep touch as an alternative, not the only route. *(Sources: [1], [7], [21])*

**R22. Minimize typing, precise selection, and drag-and-drop.**  
Offer choosers, steppers, large +/− buttons, presets, tap-to-select, chunked editing, and autosave instead of free-text or drag-heavy flows. CHI 2026's review of e-reader studies reports that highlighting and note-taking are often "too difficult, time-consuming, or awkward" because of low interaction fluidity, precise selection, and cumbersome text entry. When typing is unavoidable, keep forms short, avoid live validation and layout shifts, and never lose drafts. *(Sources: [1], [7], [17])*

### D. Navigation, layout, and information architecture

**R23. Keep navigation persistent, consistent, and shallow.**  
Use stable top/bottom bars with visible Back/Home and clear current-location cues, keep the same control positions and meanings across screens, and keep task depth short. Pearson et al. found short sequences and consistent button behavior critical on slow e-ink devices; CHI 2026 keeps navigation and content containers fixed to reduce redraws. *(Sources: [1], [7], [17])*

**R24. Limit information per view; one primary task per screen.**  
Favor content-first layouts, simple lists, and static detail pages over dense dashboards, multi-column tables, and live widgets. Progressive disclosure into separate static screens is better than cramming or animating. A 2025 think-aloud study of e-reader apps found users' interactions concentrated on content and interactive feedback far more than appearance settings; keep settings and secondary chrome out of the way. *(Sources: [1], [2], [8])*

**R25. Lock layout geometry and reserve space.**  
Reserve room for labels, progress, badges, and validation so data changes do not reflow the page; avoid overlays covering primary content; handle long text, localization, and 200% text without clipping. On list pages, keep row heights fixed; when paging, keep icons and graphics in the same positions and swap only text. CHI 2026 calls the stability goal "fit in the lines". *(Sources: [1], [7])*

**R26. Present sheets, dialogs, and menus as static, high-contrast, bordered layers.**  
Skip slide-in and fade animations; use a clear border, strong contrast, and an obvious Close/Back/Cancel action. Keep underlying content stable rather than reflowing it around overlays, and make dismissal reachable by a visible button and system Back. *(Sources: [1], [18])*

**R27. Make navigation and state recoverable.**  
Preserve page/scroll position, selected item, and unsaved drafts across refresh, rotation, font-size changes, backgrounding, and re-sync. Show what changed after sync or refresh with a static summary, and do not silently reset the user's place when text reflows. This is the engineering counterpart of layout stability and consistent magnification. *(Sources: [1], [7], [17])*

### E. Reading, writing, and content

**R28. Make the reading surface primary and paginated.**  
Give the page most of the screen, keep chrome minimal and consistent, offer clear page turns and progress, and let users control font size, line spacing, and margins. A 2025 eye-tracking study (N=80) found reading time and fixation counts on a dedicated e-reader comparable to iPad and print (PC differed); the 2026 network meta-analysis ranked paper above tablets, e-readers, computers, and smartphones for comprehension, and found a paper advantage when scrolling was required. Because pagination-vs-scrolling comprehension evidence is mixed, paginate to protect e-ink refresh behavior and reading context, not to claim a comprehension boost. *(Sources: [1], [4], [5], [6])*

**R29. Make active reading lightweight and visible.**  
Provide one-tap highlight/bookmark with visible added state, large selection handles, an in-place annotation list, and easy undo; avoid nested menus. The CHI 2026 review reports that annotation tools on e-readers consistently fall short of paper because of precision and text-entry friction, and Pearson et al. likewise flagged hidden bookmark and markup controls. If you support handwriting, keep tools simple and do not disturb the reading layout. *(Sources: [1], [7], [8])*

**R30. Quiet interruptions and preserve context.**  
Suppress non-essential notifications, badges, and live status while reading; offer a focus mode; batch sync and status updates into low-distraction moments. Keep reading position and page/location cues stable across reflow, and show progress statically. *(Sources: [1], [2], [7], [17])*

### F. Accessibility, power, and future-proofing

**R31. Meet WCAG 2.2 AA and go beyond its floors on e-ink.**  
Text contrast at least 4.5:1 (3:1 for large text: 18 pt, or 14 pt bold); aim for 3:1 on icons, borders, and control boundaries; text must resize to 200% without loss of content or functionality; targets at least 24×24 CSS px or spaced; visible focus; full keyboard and screen-reader support; no color-only, hover-only, or gesture-only information. On e-ink, raise target sizes and test with real users at 150–200% text. *(Sources: [1], [3], [10])*

**R32. Make static states the default and minimize display work and wakeups.**  
Because e-paper consumes display power only while refreshing and holds an image without power, build screens that can stay still: no live clocks, tickers, video, endless loaders, or periodic auto-refresh; refresh in batches on user action. Audit background timers and wakeups on the device as well. *(Sources: [1], [2], [9])*

**R33. Design for the environment, not the demo room.**  
Test in bright sunlight and glare, dim rooms with front light at several brightness/warmth settings, cold temperatures (particles move more slowly; some embedded displays are specified down to around 0 °C), low battery, and after long idle. Reflective screens gain readability in bright light and lose contrast in dim light; front-light settings change the perceived result. *(Sources: [1], [9], [15])*

**R34. Treat 2025–2026 breakthroughs as progressive enhancement, not baseline.**  
Kaleido 4 (announced 15 October 2026) is vendor-claimed at up to 18 fps with 4,096 colors, debuting on Hanvon's M10C II in China; most color e-readers in 2026 still use Kaleido 3. Nature's October 2025 "retina e-paper" (electrochromic WO₃ metapixels, >25,000 PPI, video-rate) is a laboratory demonstration aimed at VR, not a shipping e-reader panel. Keep video and rich-color experiences optional; never require them for core tasks. *(Sources: [11], [12], [16])*

---

## How current is the evidence?

**Most directly relevant new research (2026).** The CHI 2026 paper by Skorupska et al. [1] is the strongest current source for app-level e-ink UX. It presents an open e-paper design system (released as Mudita Mindful Design [2]) and an exploratory in-house UX study with 24 participants that logged 143 usability issues across apps built with the system. It identifies three persistent challenges:

1. **Designing visible interactions and feedback to counter low responsiveness**—users doubted delayed actions and rarely trusted hidden gestures.
2. **Maintaining legibility and visual differentiation in true black-and-white interfaces**—without color or grayscale, shape, size, placement, and labels must carry all meaning.
3. **Communicating successful interactions and states while minimizing ghosting and extending battery life**—execution-only feedback is insufficient when the UI changes subtly or responds late.

The study is exploratory: it used one custom e-paper device, had no control group, and the design system was updated after the findings. Treat its direction as strong and its specific dimensions as starting points to validate on your hardware.

**Reading performance and comprehension (2025–2026).** The evidence is more nuanced than slogans:

- **E-readers are close to print for reading behavior.** In a 2025 eye-tracking study of 80 university students, mean fixation duration differed only on a PC; reading time and fixation counts were comparable across a dedicated e-reader, iPad, and printed book [5].
- **Device ranking and scrolling matter.** A January 2026 network meta-analysis (56 studies, 79 effect sizes) ranked paper highest for comprehension, followed by tablets, e-readers, computers, and smartphones. When scrolling was required, paper outperformed digital devices by Hedges' g = 0.35–0.48; when scrolling was not required, differences were small and unreliable (g = 0.03–0.12) [4].
- **Pagination is not proven to improve comprehension by itself.** A 2025 CHI extended-abstract study with 100 phone readers found no significant differences between pagination and scrolling in comprehension, reading duration, or workload [6]. On e-ink, pagination is still preferable because it bounds refresh cost, ghosting, and layout instability—not because it guarantees better comprehension.

**Visual fatigue and health claims.** A longitudinal 2013 study (N=12, >1 hour per session) found LCD reading produced more visual fatigue than e-ink or paper, with e-ink statistically similar to paper [19]. A 2025 ocular study (108 eyes, 20-minute sessions) found moderate reading produced measurable changes with more pronounced effects after the e-book reader on some measures, while high-order aberrations were unaffected [20]. The literature is not unanimous and depends on device, lighting, content, and measure. Do not market e-ink as medically protective; design for comfortable contrast, adjustable type, and reduced flicker/refresh disturbance.

**Engineering and display physics.** Reflective displays use ambient light and have different reflectance/contrast/refresh trade-offs than emissive screens [15]. Ghosting is history- and temperature-dependent; research such as Ghostbuster (IEEE TCAD, 2024) shows that software-side image compensation can reduce perceived ghosts on real EPDs [14]. For app developers, the actionable part is to reduce and batch updates, keep stable regions stable, and give the controller/OS a chance to do periodic cleanup. Refresh timing figures from embedded-panel documentation [9] are not universal: they depend on panel size, waveform, temperature, and controller.

**Color e-paper in late 2026.** E Ink announced Kaleido 4 on 15 October 2026 with vendor claims versus Kaleido 3 of doubled color gamut volume (>40K), +15% white reflectance, +50% contrast, and video playback up to 18 fps; the first product is Hanvon's M10C II in China [11]. The Verge notes it still produces only 4,096 colors, at lower resolution than black-and-white text, and that no new Amazon or Kobo device had been announced at launch; existing color e-readers such as Kindle Colorsoft and Kobo Libra Colour use Kaleido 3 [12]. Independent readability testing of Kaleido 4 is not yet available. Meanwhile, the 2025 Nature "retina e-paper" paper demonstrates a different, lab-stage electrochromic technology for tiny high-resolution VR displays—not a near-term replacement for e-reader panels [16].

**Where guidance is thinner.** There is little large-scale controlled research comparing specific UI patterns across modern e-ink devices. Much practical detail comes from vendor/platform guidance (Onyx [3], E Ink [22], Mudita [2]), practitioner writing (Intent [17], Readest [18]), and older foundational HCI work (Pearson et al., 2010 [7]). Those sources are valuable but should be treated as starting points, not laws. Dark-mode behavior, color-panel accessibility, and long-term ghosting under real app workloads remain under-studied. Measure on your own target device.

---

## Pre-ship acceptance checklist

- [ ] Tested on the actual monochrome e-ink device at 100% and 200% text, with long content and cold start.
- [ ] If color is supported, tested on a real color panel; hierarchy and status still work in grayscale.
- [ ] No hidden gesture is the only route to a primary action; all controls are visibly represented.
- [ ] Every tap produces immediate, persistent static feedback; delayed actions cannot be mistaken for failures.
- [ ] No loops, transitions, ripple, kinetic scrolling, live clocks, or auto-updating badges remain.
- [ ] Long lists and documents are paginated or chunked; no nested scrolling.
- [ ] Full-refresh points are defined; repeated navigation does not leave visible ghosting.
- [ ] Text contrast is at least 4.5:1 (3:1 large text); no information is conveyed by color alone.
- [ ] Primary touch targets are at least 48 dp and well spaced; keyboard/hardware-key/remote operation works.
- [ ] Works outdoors, in dim rooms, with front light on/off, and after cold soak.
- [ ] Layout stays stable when labels, badges, validation messages, or sync state change.
- [ ] Task success/time, mistaken taps, repeated taps, ghosting complaints, and refresh count are recorded.

---

## Sources

1. Skorupska, K. H., Omelan, T., Hamerlik, A., Kopacz, A., Cnotkowski, D., Kowalski, J., Muczynski, B., Nielek, R., Wierzbicki, A., & Biele, C. (2026). *A Dedicated E-Paper Design System for Mobile Phones: Limitations, Design Process and Implementation Insights.* Proceedings of the 2026 CHI Conference on Human Factors in Computing Systems (CHI '26), Article 288, pp. 1–16. Published 13 April 2026. https://doi.org/10.1145/3772318.3791459
2. Mudita. *Mudita Mindful Design (MMD).* Design system for E Ink on Android (GitHub repository, latest commit 18 June 2026); "Introducing Mudita Mindful Design" blog (17 October 2025); Zeroheight documentation. https://github.com/mudita/MMD · https://mudita.com/community/blog/introducing-mudita-mindful-design/ · https://zeroheight.com/956ff055a/p/79359a-mudita-mindful-design
3. Onyx International. *How to develop Apps for BOOX eink device* and *App development Guidelines for R65/C65.* GitHub developer docs, accessed 28 December 2026. https://github.com/onyx-intl/OnyxAndroidDemo/blob/master/doc/Eink-Develop-Guide.md · https://github.com/onyx-intl/public-wiki/blob/master/App-development-Guidelines-for-R65-C65.md
4. Clinton-Lisell, V., & Litzinger, C. (2026). *Decoding digital reading: a network meta-analysis of comprehension across devices.* Education and Information Technologies, 31, 1611–1643. Published 4 January 2026. https://doi.org/10.1007/s10639-025-13843-8
5. Mendhakar, A., Sierak, K., Chana, K., & Leder, H. (2025). *Does the reading platform matter? An eye-tracking study.* AILA Review, 38(1), 105–128. https://doi.org/10.1075/aila.24033.men
6. Joshi, N., Casiez, G., & Vogel, D. (2025). *Is Pagination Better than Scrolling when Reading on a Phone?* Extended Abstracts of the CHI Conference on Human Factors in Computing Systems (CHI EA '25), Article 361, pp. 1–6. Published 25 April 2025. https://doi.org/10.1145/3706599.3720178
7. Pearson, J., Buchanan, G., & Thimbleby, H. (2010). *HCI design principles for ereaders.* Proceedings of the Third Workshop on Research Advances in Large Digital Book Repositories and Complementary Media (BooksOnline '10). https://doi.org/10.1145/1871854.1871860
8. Najafgholinejad, A., & Safavi, Z. (2025). *Mental Models and User Experience in E-Reader Applications.* Library and Information Science Research, 15(1), 57–76. https://doi.org/10.22067/infosci.2025.90205.1221
9. Waveshare. *ESP32 E-Paper Tutorial: Electrophoretic Display Principles and Full/Partial Refresh Driving.* Documentation, accessed 28 December 2026. https://docs.waveshare.com/ESP32-Peripheral-Tutorials/Display/E-Paper
10. W3C Web Accessibility Initiative. *Understanding WCAG 2.2: Contrast (Minimum) 1.4.3*, *Target Size (Minimum) 2.5.8*, and *Resize Text 1.4.4*. https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html · https://www.w3.org/WAI/WCAG22/Understanding/target-size-minimum.html · https://www.w3.org/WAI/WCAG22/Understanding/resize-text.html
11. E Ink. *E Ink Launches Latest Version of Color ePaper Platform, E Ink Kaleido 4.* Press release, 15 October 2026. https://www.eink.com/news/detail/EInk-Launches-Latest-Version-of-Color-ePaper-Platform-E-Ink-Kaleido-4
12. The Verge. *E Ink upgraded the screen found in most color e-readers.* 15 October 2026. https://www.theverge.com/tech/1011384/e-ink-paper-color-kaleido-4-screen-upgrade-gamut-contrast-brightness
13. E Ink. *6" E Ink Carta 1300 monochrome ePaper Display (ED060KC6).* Product specification page, accessed 28 December 2026. https://www.eink.com/product/detail/ED060KC6
14. Hu, T., Cui, M., Lv, M., Yang, T., Zhou, Y., Deng, Q., Xue, C. J., & Guan, N. (2024). *Ghostbuster: A Software Approach for Reducing Ghosting Effect on Electrophoretic Displays.* IEEE Transactions on Computer-Aided Design of Integrated Circuits and Systems, 43(11), 3780–3791. https://doi.org/10.1109/TCAD.2024.3446711
15. Herle, D., Martin, O. J. F., Villanueva, L. G., & Quack, N. (2024). *Emulating paper: a review of reflective display technologies.* Journal of Optical Microsystems, 4(2), 020901. https://doi.org/10.1117/1.JOM.4.2.020901
16. Santosa, A. S. S., Chang, Y.-W., Dahlin, A. B., Österlund, L., Volpe, G., & Xiong, K. (2025). *Video-rate tunable colour electronic paper with human resolution.* Nature, 646, 1089–1095. Published 22 October 2025. https://doi.org/10.1038/s41586-025-09642-3
17. Schmidtke, P. (2023). *How to Design for E-Ink Devices.* Intent blog, 20 March 2023. https://www.withintent.com/blog/e-ink-design/
18. Readest. *Readest Design Language (DESIGN.md).* GitHub, accessed 28 December 2026 (contains July 2026 changes). https://github.com/readest/readest/blob/main/apps/readest-app/DESIGN.md
19. Benedetto, S., Drai-Zerbib, V., Pedrotti, M., Tissier, G., & Baccino, T. (2013). *E-Readers and Visual Fatigue.* PLOS ONE, 8(12), e83676. https://doi.org/10.1371/journal.pone.0083676
20. Arcas-Carbonell, M., Orduna-Hospital, E., Mechó-García, M., Munarriz-Escribano, M., & Sánchez-Cano, A. (2025). *Ocular Aberrations and Retinal Thickness Variations After Moderate-Term Reading on Electronic Devices by Age.* Photonics, 12(1), 16. Published online 27 December 2024. https://doi.org/10.3390/photonics12010016
21. Farrell, N. (2026). *Finally, a Kindle Page Turner From Kindle* (page title: "I Tried Amazon's New Kindles. Buy This Accessory Instead (2026)"). WIRED, 4 November 2026. https://www.wired.com/story/finally-a-kindle-page-turner/
22. E Ink. *Digital Paper Tablet Solution for Business.* Product and developer page, accessed 28 December 2026. https://go.eink.com/digital-paper-tablet-new
