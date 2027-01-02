// Compare ICU 74 with and without the air/OS calendar and likely-subtags patches.
// c++ icu-calendar.cpp -o calendar -licui18n -licuuc -licudata
// Run ./calendar > before on the original image and ./calendar > after
// on the new image, then cmp before after. Use the same ICU data for both.

#include <unicode/ucal.h>
#include <unicode/uclean.h>
#include <unicode/uloc.h>

#include <cstdio>


static bool
checkLocale(const char* name)
{
	const UChar gmt[] = {'G', 'M', 'T', 0};
	UErrorCode status = U_ZERO_ERROR;
	UCalendar* calendar = ucal_open(gmt, 3, name, UCAL_DEFAULT, &status);
	if (U_SUCCESS(status)) {
		const char* type = ucal_getType(calendar, &status);
		const char* valid = ucal_getLocaleByType(calendar, ULOC_VALID_LOCALE, &status);
		const char* actual = ucal_getLocaleByType(calendar, ULOC_ACTUAL_LOCALE, &status);
		if (U_SUCCESS(status)) {
			printf("%s %s %s %s %d %d", name, type, valid, actual,
				ucal_getAttribute(calendar, UCAL_FIRST_DAY_OF_WEEK),
				ucal_getAttribute(calendar, UCAL_MINIMAL_DAYS_IN_FIRST_WEEK));
			for (int i = UCAL_SUNDAY; i <= UCAL_SATURDAY; i++) {
				auto day = static_cast<UCalendarDaysOfWeek>(i);
				auto kind = ucal_getDayOfWeekType(calendar, day, &status);
				printf(" %d", kind);
				if (kind == UCAL_WEEKEND_ONSET || kind == UCAL_WEEKEND_CEASE)
					printf("/%d", ucal_getWeekendTransition(calendar, day, &status));
			}
			puts("");
		}
	}
	ucal_close(calendar);
	if (U_FAILURE(status))
		fprintf(stderr, "%s: %s\n", name, u_errorName(status));
	// A previous case may have initialized the full matcher. The next
	// locale must exercise the same path as the first date in a process.
	u_cleanup();
	return U_SUCCESS(status);
}


int
main()
{
	int count = uloc_countAvailable();
	if (count == 0)
		return 1;
	for (int i = 0; i < count; i++) {
		if (!checkLocale(uloc_getAvailable(i)))
			return 1;
	}

	const char* extra[] = {
		"en_US@rg=gbzzzz", "en_Latn_US", "zh_Hant_TW", "zh_Hans", "und", "root",
		"fr_CA@calendar=iso8601", "ar_SA@calendar=islamic", "th_TH", "en_US_POSIX",
		"en_001", "fa_IR", "es_419", "en_US@fw=mon", "en_US@calendar=hebrew",
		"iw", "in", "ji", "zz", "und_Latn", "en@calendar=iso8601"
	};
	for (const char* name : extra) {
		if (!checkLocale(name))
			return 1;
	}
	return 0;
}
