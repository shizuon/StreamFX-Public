# Build against the headers and binaries of the same published OBS version.
set(OBS_RELEASE_CANDIDATE 0)
set(OBS_BETA 0)
configure_file("${OBS_SOURCE_DIR}/libobs/obsconfig.h.in" "${PROJECT_BINARY_DIR}/config/obsconfig.h" @ONLY)

add_library(OBS::libobs SHARED IMPORTED)
add_library(OBS::obs-frontend-api SHARED IMPORTED)
target_include_directories(OBS::libobs INTERFACE
	"${OBS_SOURCE_DIR}/libobs" "${PROJECT_BINARY_DIR}/config" "${DepsPath}/include")
target_include_directories(OBS::obs-frontend-api INTERFACE "${OBS_SOURCE_DIR}/frontend/api")

if(APPLE)
	set_target_properties(OBS::libobs PROPERTIES
		IMPORTED_LOCATION "${OBS_RUNTIME_DIR}/libobs.framework/Versions/A/libobs")
	set_target_properties(OBS::obs-frontend-api PROPERTIES
		IMPORTED_LOCATION "${OBS_RUNTIME_DIR}/obs-frontend-api.dylib")
elseif(WIN32)
	target_include_directories(OBS::libobs INTERFACE "${OBS_SOURCE_DIR}/deps/w32-pthreads")
	foreach(name IN ITEMS obs obs-frontend-api)
		if(name STREQUAL "obs")
			set(target OBS::libobs)
		else()
			set(target OBS::obs-frontend-api)
		endif()
		set(dll "${OBS_RUNTIME_DIR}/${name}.dll")
		execute_process(COMMAND "${CMAKE_LINKER}" /dump /exports "${dll}"
			OUTPUT_VARIABLE exports COMMAND_ERROR_IS_FATAL ANY)
		string(REGEX MATCHALL "[0-9]+ +[0-9A-F]+ +[0-9A-F]+ +[a-zA-Z_][a-zA-Z0-9_]*" entries "${exports}")
		set(def "LIBRARY ${name}.dll\nEXPORTS\n")
		foreach(entry IN LISTS entries)
			string(REGEX REPLACE "^.* " "" symbol "${entry}")
			string(APPEND def "${symbol}\n")
		endforeach()
		file(WRITE "${PROJECT_BINARY_DIR}/${name}.def" "${def}")
		execute_process(COMMAND "${CMAKE_AR}" /nologo /machine:x64
			"/def:${PROJECT_BINARY_DIR}/${name}.def" "/out:${PROJECT_BINARY_DIR}/${name}.lib"
			COMMAND_ERROR_IS_FATAL ANY)
		set_target_properties(${target} PROPERTIES
			IMPORTED_LOCATION "${dll}" IMPORTED_IMPLIB "${PROJECT_BINARY_DIR}/${name}.lib")
	endforeach()
endif()
