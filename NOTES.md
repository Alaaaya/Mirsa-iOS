التعديل محلي على الفرع mirsa/store-reauth-2042 فوق النسخة 707d6da7dbcccc9dc3361fe93a9639739a7f6ab8. ما صار commit أو push أو merge أو نشر، وما تم تشغيله على جهاز. الملف store-2042.patch يشمل التعديلات والاختبارات الجديدة، وبيحتاج نفس النسخة الأساسية.

تنفيذ تسجيل الدخول والتنزيل اتعدّل حسب المواصفات المعطاة. طلب التنزيل الأساسي صار ent/download مع مولّد kbsync الموجود. هوية الجهاز ثابتة، ومنطقة الحساب الكاملة والكوكيز بتنحفظ. رفض الجلسة بيسمح بمحاولة تجديد واحدة بكلمة السر المحفوظة اختيارياً بسلسلة مفاتيح الجهاز، بدون شراء تلقائي للتطبيقات. رمز التحقق بيكمّل نفس محاولة الدخول. تغيير الحساب أو الخروج بيلغي صلاحية النتائج القديمة. رسائل الجلسة والدفع والمنطقة الجديدة موجودة بالعربي والإنجليزي والألماني والكورمانجي والسوراني.

نجحت 13 حالة تشغيل لمنطق الاسترجاع الفعلي و17 دالة اختبار لاختيار الحساب وخصوصية كلمة السر، باستخدام بدائل محلية للحدود الخارجية على Linux. اختبارات اختيار الحساب اشتغلت مع محوّل تأكيدات بيوقف عند الفشل، مو عبر مشغّل XCTest الكامل. نجح فحص صياغة ملفات Swift المعدّلة والجديدة وفحص git diff --check. المراجعة المستقلة للقراءة فقط ما لقت عائق مهم.

ما صار بناء iOS كامل أو اختبار على آيفون. واجهات SwiftUI، التنفيذ الفعلي لطلبات الشبكة ومولّد kbsync والتكامل الكامل مع StoreEngine ما انجرّبوا بالتشغيل. اختبارات بروتوكول المصادقة والكوكيز والتنزيل المضافة موجودة ككود واجتازت فحص الصياغة، بس ما تم تشغيل حزمة اختبارات ApplePackage. ما في ادعاء إن الخطأ 2042 انحل على جهازك.

افتراض غير مثبت على الجهاز إن اختلاف طلب التنزيل أو بيانات الجلسة هو سبب الخطأ الحالي. تفسير أكواد الخدمة وتفاصيل الطلبات هون مبني على المواصفات المعطاة، مو إثبات من جلسة Apple حقيقية. النصوص الجديدة باللغات الخمسة اتراجعت بالمصدر فقط، مو بصرياً على جهاز.

لتكرار اختبارات Linux، شغّل python3 scripts/appstore/store-reauth-tests.py مع إعداد SWIFT_FRONTEND وCLANG لأدوات متوافقة. الاختبارات بتستخدم بدائل داخل scripts/appstore/fixtures/store-reauth2042، وما بتتصل بالشبكة ولا بحساب حقيقي. الأدوات المختصرة للـLinux ما بتعوض بناء iOS.

This is a local patch on mirsa/store-reauth-2042 against 707d6da7dbcccc9dc3361fe93a9639739a7f6ab8. Nothing was committed, pushed, merged, published or run on a device. Apply store-2042.patch to the same base. It includes the new tests and offline fixtures.

The implementation follows the supplied behavior specification. It uses ent/download with the existing kbsync generator, a stable device GUID, retained full storefront metadata and scoped cookie updates. Session recovery allows one sign-in attempt using an optionally saved password. Verification continues the same authentication session. Account changes invalidate stale results. Owned downloads never acquire a license automatically. New session and commerce messages have Arabic, English, German, Kurmanji and Sorani variants.

Thirteen production recovery scenarios and seventeen production account-selection and password-privacy test bodies passed against offline boundary mocks on Linux. Selection assertions used a fatal-assertion adapter rather than the full XCTest runner. Changed and new Swift sources passed syntax parsing. git diff --check passed. An independent read-only review found no significant blocker.

No full iOS build or device test was performed. SwiftUI behavior, actual network requests, the native kbsync execution and the concrete StoreEngine integration were not runtime-tested. Added authentication, cookie and download protocol tests passed syntax parsing but the ApplePackage test suite was not executed. This is not confirmation that the reported 2042 failure is fixed on an iPhone.

The suspected relationship between this device failure and request or session metadata remains an unverified hypothesis. Service-code interpretations and wire fields follow the supplied specification, not a live Apple session. Five-language wording was reviewed in source only, not visually on a device.

To rerun the offline checks, use python3 scripts/appstore/store-reauth-tests.py with compatible SWIFT_FRONTEND and CLANG tools. Fixtures live under scripts/appstore/fixtures/store-reauth2042. The runner makes no network or account requests. The reduced Linux toolchain is not an iOS build substitute.


تحديث موافق عليه، خيار «تذكّر كلمة السر» موجود تحت حقل كلمة السر بالواجهتين ومفعّل افتراضياً، باللغات الخمسة. النص العربي أعلى البطاقة وتحت الحقول مطابق حرفياً للنص المعتمد، ومعه ترجمات للغات الأربع. الشرح الموسّع بيوضح استخدام كلمة السر لمحاولة دخول صامتة واحدة فقط بعد 1008 أو 2034 أو 2042، بدون مزامنة. كلمة السر المحفوظة وحدها تستخدم AfterFirstUnlockThisDeviceOnly ضمن Keychain، بما فيها مفاتيح الحسابات ذات النطاق الخاص. بقية بيانات الجلسة بتحتفظ بدرجة الحماية السابقة. ما في تسجيل لكلمة السر بالسجلات.

إطفاء الخيار بيمسح كلمة السر المحفوظة فوراً بدون حاجة لإذن شبكة. تسجيل دخول والخيار مطفأ ما بيحفظها. إطفاؤه خلال انتظار رمز التحقق بيمنع حفظها بعد نجاح التحقق. تسجيل الخروج بيمسحها. كلمات السر من صيغ الجلسات القديمة بتنحذف من بيانات الجلسة وما بتنتقل تلقائياً لحفظ اختياري. خيار الواجهة افتراضياً شغّال بكل عرض جديد، لكن تشغيله لحاله ما بيخترع كلمة سر محفوظة، الحفظ بيصير فقط بعد تسجيل دخول ناجح بالخيار مفعّل.

الاختبارات الجديدة بتغطي الحفظ الافتراضي، تعطيل الحفظ، الحذف الفوري، الحذف عند الخروج، إطفاء الخيار خلال رمز التحقق، مرور الخيار عبر واجهة الحسابات، والحذف رغم رفض إذن الشبكة، ومنع محاولة الدخول الصامتة بعد التعطيل. اختيار درجة حماية Keychain وعدم المزامنة اتراجعوا من المصدر فقط، مو باختبار Keychain فعلي على جهاز.

The approved Remember password toggle is directly under the password field in both sign-in layouts, on by default, with all five languages. The top-card and under-field Arabic wording matches the approved text exactly, with translations into the other four languages. The expandable guide explains that saved credentials are used only for one silent re-login after 1008, 2034 or 2042. Only the separate remembered credential uses AfterFirstUnlockThisDeviceOnly, including account-scoped keys. Synchronization is disabled. Other session items retain their previous accessibility. Passwords are never logged.

Turning the toggle off deletes the stored password immediately without network authorization. Signing in while off never stores it. Turning it off during verification prevents a later successful code submission from storing it. Signing out deletes it. Legacy session passwords are stripped, never implicitly enrolled into remembered credentials. The UI starts on when newly created, but enabling the toggle alone does not recreate a password. A successful sign-in with the option enabled is required.

New offline tests cover default saving, disabled saving, immediate deletion, sign-out deletion, opting out during verification, wrapper propagation, deletion despite denied network authorization, and suppression of silent login after opting out. Keychain accessibility and synchronization attributes were reviewed in source only, not tested against device Keychain services.
