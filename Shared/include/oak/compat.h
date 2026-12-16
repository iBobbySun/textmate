#ifndef COMPAT_H_RD1Z6YZA
#define COMPAT_H_RD1Z6YZA

#include <sys/sysctl.h>
#include <stdio.h>

namespace oak
{
	inline void os_version (size_t* major, size_t* minor, size_t* patch)
	{
		*major = *minor = *patch = 0;
		char buf[64];
		size_t len = sizeof(buf);
		if(sysctlbyname("kern.osproductversion", buf, &len, nullptr, 0) == 0)
			sscanf(buf, "%zu.%zu.%zu", major, minor, patch);
	}

	inline size_t os_major () { size_t a, b, c; os_version(&a, &b, &c); return a; }
	inline size_t os_minor () { size_t a, b, c; os_version(&a, &b, &c); return b; }
	inline size_t os_patch () { size_t a, b, c; os_version(&a, &b, &c); return c; }

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	inline OSStatus execute_with_privileges (AuthorizationRef authorization, std::string const& pathToTool, AuthorizationFlags options, char* const* arguments, FILE** communicationsPipe)
	{
		return AuthorizationExecuteWithPrivileges(authorization, pathToTool.c_str(), options, arguments, communicationsPipe);
	}
#pragma clang diagnostic pop
} /* oak */

#endif /* end of include guard: COMPAT_H_RD1Z6YZA */
