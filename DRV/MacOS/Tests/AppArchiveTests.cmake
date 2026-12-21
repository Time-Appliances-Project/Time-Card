# SPDX-License-Identifier: BSD-3-Clause
if(NOT DEFINED TIMECARD_APP_ARCHIVE)
    message(FATAL_ERROR "TIMECARD_APP_ARCHIVE is required")
endif()
execute_process(
    COMMAND /usr/libexec/PlistBuddy -c "Print :ApplicationProperties:ApplicationPath"
        "${TIMECARD_APP_ARCHIVE}/Info.plist"
    RESULT_VARIABLE archive_result
    OUTPUT_VARIABLE archive_app_path
    ERROR_VARIABLE archive_error
    OUTPUT_STRIP_TRAILING_WHITESPACE
)
if(NOT archive_result EQUAL 0 OR
   NOT archive_app_path STREQUAL "Applications/Time Card Studio.app")
    message(FATAL_ERROR "expected an application archive, not a generic archive: ${archive_error}")
endif()
set(TIMECARD_APP_BUNDLE "${TIMECARD_APP_ARCHIVE}/Products/${archive_app_path}")
include("${CMAKE_CURRENT_LIST_DIR}/AppBundleTests.cmake")
message(STATUS "Application archive metadata and embedded-driver packaging passed")
