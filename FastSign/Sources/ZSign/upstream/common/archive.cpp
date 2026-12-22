#include "archive.h"
#include <array>
#include <deque>

#if defined(ZSIGN_SYSTEM_MINIZIP_NG)
#include <zip.h>
#include <unzip.h>
#elif defined(ZSIGN_SYSTEM_MINIZIP)
#include <minizip/zip.h>
#include <minizip/unzip.h>
#else
#include "third-party/minizip/zip.h"
#include "third-party/minizip/unzip.h"
#endif

void Zip::GetModificationTime(const char* path, void* zfi)
{
	zip_fileinfo* zi = (zip_fileinfo*)zfi;
	struct stat st = { 0 };
	memset(zi, 0, sizeof(zip_fileinfo));
	if (0 == stat(path, &st)) {
#ifdef _WIN32
		struct tm tm = { 0 };
		localtime_s(&tm, &st.st_mtime);
		zi->tmz_date.tm_sec = tm.tm_sec;
		zi->tmz_date.tm_min = tm.tm_min;
		zi->tmz_date.tm_hour = tm.tm_hour;
		zi->tmz_date.tm_mday = tm.tm_mday;
		zi->tmz_date.tm_mon = tm.tm_mon;
		zi->tmz_date.tm_year = tm.tm_year + 1900;
#else
		struct tm tm = { 0 };
		localtime_r(&st.st_mtime, &tm);
		zi->tmz_date.tm_sec = tm.tm_sec;
		zi->tmz_date.tm_min = tm.tm_min;
		zi->tmz_date.tm_hour = tm.tm_hour;
		zi->tmz_date.tm_mday = tm.tm_mday;
		zi->tmz_date.tm_mon = tm.tm_mon;
		zi->tmz_date.tm_year = tm.tm_year + 1900;
#endif
	}
}

// FASTSIGN (B33): bit 11 says the name is UTF-8. Set it on non-ASCII names so readers that follow the spec don't
// decode them as CP437 (they would no longer match the seal).
static int NameFlag(const string& strName)
{
	for (unsigned char c : strName) {
		if (c >= 0x80) {
			return 0x800;
		}
	}
	return 0;
}

// FASTSIGN (B27): a symlink is stored as a symlink (S_IFLNK in the external attributes, the target as the data),
// the way Apple's tools and Info-ZIP do, so frameworks keep Versions/Current and tweaks keep their links.
bool Zip::_WriteLinkToZip(void* hZip, const string& strFile, const string& strRelativePath)
{
	char szTarget[PATH_MAX + 1] = { 0 };
	ssize_t n = readlink(strFile.c_str(), szTarget, PATH_MAX);
	if (n <= 0) {
		ZLog::ErrorV(">>> Zip: can't read the symlink: %s\n", strFile.c_str());
		return false;
	}
	zip_fileinfo zi = { 0 };
	GetModificationTime(strFile.c_str(), &zi);
	zi.external_fa = ((uint32_t)(S_IFLNK | 0755)) << 16;
	if (ZIP_OK != zipOpenNewFileInZip4_64(hZip, strRelativePath.c_str(), &zi, NULL, 0, NULL, 0, NULL, 0, 0, 0, -MAX_WBITS, DEF_MEM_LEVEL, 0, NULL, 0, 0x0314, NameFlag(strRelativePath), 0)) {
		ZLog::ErrorV(">>> Zip: Failed to add file to zip: %s\n", strRelativePath.c_str());
		return false;
	}
	bool bRet = zipWriteInFileInZip(hZip, szTarget, (unsigned)n) >= 0;
	if (ZIP_OK != zipCloseFileInZip(hZip)) {   // FASTSIGN (B22)
		bRet = false;
	}
	if (!bRet) {
		ZLog::ErrorV(">>> Zip: couldn't write %s (%s)\n", strRelativePath.c_str(), strerror(errno ? errno : EIO));
	}
	return bRet;
}

bool Zip::_WriteFileToZip(void* hZip, const string& strFile, const string& strRelativePath, int zip_level)
{
	{
		struct stat lst = { 0 };
		if (0 == lstat(strFile.c_str(), &lst) && S_ISLNK(lst.st_mode)) {
			return _WriteLinkToZip(hZip, strFile, strRelativePath);
		}
	}
	FILE* fp = NULL;
	_fopen64(fp, strFile.c_str(), "rb");
	if (NULL == fp) {
		ZLog::ErrorV(">>> Zip: Failed to open file: %s\n", strFile.c_str());
		return false;
	}

	zip_fileinfo zi = { 0 };
	GetModificationTime(strFile.c_str(), &zi);
	// FASTSIGN: level 0 means STORE (no deflate framing), and keep Unix modes so executables stay executable.
	int nMethod = (0 == zip_level) ? 0 : Z_DEFLATED;
	struct stat st = { 0 };
	uint32_t uMode = (0 == stat(strFile.c_str(), &st)) ? (uint32_t)st.st_mode : (uint32_t)(S_IFREG | 0644);
	{
		// Mach-O files are executables or libraries: make sure they stay executable even when the source
		// archive carried no Unix modes (zips made on Windows).
		uint32_t magic = 0;
		if (1 == fread(&magic, sizeof(magic), 1, fp) && (magic == 0xfeedfacf || magic == 0xfeedface || magic == 0xbebafeca || magic == 0xbfbafeca)) {
			uMode |= 0755;
		}
		fseeko(fp, 0, SEEK_SET);
	}
	zi.external_fa = (uMode & 0xFFFF) << 16;
	if (ZIP_OK != zipOpenNewFileInZip4_64(hZip, strRelativePath.c_str(), &zi, NULL, 0, NULL, 0, NULL, nMethod, zip_level, 0, -MAX_WBITS, DEF_MEM_LEVEL, 0, NULL, 0, 0x0314, NameFlag(strRelativePath), (st.st_size >= 0xFFFFFFFFLL) ? 1 : 0)) {
		fclose(fp);
		ZLog::ErrorV(">>> Zip: Failed to add file to zip: %s\n", strRelativePath.c_str());
		return false;
	}

	bool bRet = true;
	char buffer[256 * 1024]; // FASTSIGN: was 4 KB
	size_t bytes_read = fread(buffer, 1, sizeof(buffer), fp);
	while (bytes_read > 0) {
		if (zipWriteInFileInZip(hZip, buffer, (uint32_t)bytes_read) < 0) {
			bRet = false;
			break;
		}
		bytes_read = fread(buffer, 1, sizeof(buffer), fp);
	}
	if (ferror(fp)) {
		bRet = false;
	}

	// FASTSIGN (B22): closing the entry flushes it; a full disk shows here. Upstream ignored it, so a truncated
	// zip came back as success.
	int nErr = bRet ? 0 : errno;
	if (ZIP_OK != zipCloseFileInZip(hZip) && bRet) {
		bRet = false;
		nErr = errno;
	}
	fclose(fp);
	if (!bRet) {
		ZLog::ErrorV(">>> Zip: couldn't write %s (%s)\n", strRelativePath.c_str(), strerror(nErr ? nErr : EIO));
	}
	return bRet;
}

bool Zip::_CreateFolderToZip(void* hZip, const string& strFolder, const string& strRelativePath, int zip_level)
{
	zip_fileinfo zi = { 0 };
	GetModificationTime(strFolder.c_str(), &zi);
	zi.external_fa = ((uint32_t)(S_IFDIR | 0755) << 16) | 0x10;
	if (ZIP_OK != zipOpenNewFileInZip4_64(hZip, strRelativePath.c_str(), &zi, NULL, 0, NULL, 0, NULL, 0, 0, 0, -MAX_WBITS, DEF_MEM_LEVEL, 0, NULL, 0, 0x0314, NameFlag(strRelativePath), 0)) {
		ZLog::ErrorV(">>> Zip: Failed to create folder to zip: %s\n", strRelativePath.c_str());
		return false;
	}
	if (ZIP_OK != zipCloseFileInZip(hZip)) {   // FASTSIGN (B22)
		ZLog::ErrorV(">>> Zip: couldn't write %s (%s)\n", strRelativePath.c_str(), strerror(errno ? errno : EIO));
		return false;
	}
	return true;
}

bool Zip::Archive(const string& strFolder, const string& strZipFile, int nZipLevel, bool bPayloadOnly)
{
	 if (nZipLevel < 0 || nZipLevel > 9) {
		ZLog::ErrorV(">>> Zip: Invalid compression level: %d\n", nZipLevel);
        return false;
    }
    
    zipFile zf = zipOpen64(strZipFile.c_str(), 0);
    if (!zf) {
		ZLog::ErrorV(">>> Zip: Failed to create zip file: %s\n", strZipFile.c_str());
        return false;
    }

	bool bRet = true;
	// FASTSIGN (B35): an IPA is Payload/ only; nothing else in the folder is zipped.
	auto filter = [&](bool bFolder, const string& strPath) {
		if (!bPayloadOnly) {
			return false;
		}
		string strRelativePath = strPath.substr(strFolder.size() + 1);
		return strRelativePath != "Payload" && 0 != strRelativePath.rfind("Payload/", 0);
	};
	ZFile::EnumFolder(strFolder.c_str(), true, filter, [&](bool bFolder, const string& strPath) {
		string strRelativePath = strPath.substr(strFolder.size() + 1);
		ZUtil::StringReplace(strRelativePath, "\\", "/");

#ifdef _WIN32
		iconv ic;
		strRelativePath = ic.A2U8(strRelativePath);
#endif

		if (bFolder) {
			strRelativePath += "/";
			if (!_CreateFolderToZip(zf, strPath, strRelativePath, nZipLevel)) {
				bRet = false;
				return true;
			}
		} else {
			if (!_WriteFileToZip(zf, strPath, strRelativePath, nZipLevel)) {
				bRet = false;
				return true;
			}
		}
		return false;
	});

	// FASTSIGN (B22): zipClose writes the central directory; without it the zip is unreadable.
	if (ZIP_OK != zipClose(zf, NULL) && bRet) {
		ZLog::ErrorV(">>> Zip: couldn't finish %s (%s)\n", strZipFile.c_str(), strerror(errno ? errno : EIO));
		bRet = false;
	}
	return bRet;
}

bool Zip::_EnumZipItems(const char* zip_file, enum_zip_items_callback callback)
{
	unzFile uf = unzOpen64(zip_file);
	if (NULL == uf) {
		return false;
	}

	unz_global_info64 gi;
	if (UNZ_OK != unzGetGlobalInfo64(uf, &gi)) {
		unzClose(uf);
		return false;
	}

	bool bRet = true;
	unz_file_info64 fi = { 0 };
	char szPath[PATH_MAX] = { 0 };
	for (uint64_t i = 0; i < gi.number_entry; i++) {
		if (UNZ_OK != unzGetCurrentFileInfo64(uf, &fi, szPath, PATH_MAX, NULL, 0, NULL, 0)) {
			bRet = false;
			break;
		}

		// FASTSIGN (B33): names are kept byte for byte (upstream trimmed spaces, renaming files). A name that
		// doesn't fit or holds a NUL byte is refused rather than shortened.
		if (fi.size_filename >= PATH_MAX || strlen(szPath) != fi.size_filename) {
			ZLog::ErrorV(">>> Zip: an entry name is too long or contains a NUL byte: %s\n", szPath);
			bRet = false;
			break;
		}
		string strPath = szPath;

#ifdef _WIN32
		iconv ic;
		strPath = ic.U82A(strPath);
#endif

		bool bFolder = false;
		if (!strPath.empty() && ('/' == strPath.back())) {
			bFolder = true;
			strPath.pop_back();
		}

		if (strPath.empty()) {
			if (i < gi.number_entry - 1) {
				if (UNZ_OK != unzGoToNextFile(uf)) {
					bRet = false;
					break;
				}
			}
			continue;
		}

		if (NULL != callback) {
			if (!callback(uf, bFolder, strPath, &fi)) {
				bRet = false;
				break;
			}
		}

		if (i < gi.number_entry - 1) {
			if (UNZ_OK != unzGoToNextFile(uf)) {
				bRet = false;
				break;
			}
		}
	}

	unzClose(uf);
	return bRet;
}

bool Zip::_ReadFileFromZip(void* hZip, const string& strPath, const string& strRootFolder)
{
	string strFile = strRootFolder + "/" + strPath;
	string strFolder = strFile;
	ZFile::PathRemoveFileSpec(strFolder);
	if (!ZFile::CreateFolder(strFolder.c_str())) {
		ZLog::ErrorV(">>> Zip: couldn't create the folder %s (%s)\n", strFolder.c_str(), strerror(errno ? errno : EIO));   // FASTSIGN (B22)
		return false;
	}

	// FASTSIGN: restore Unix permission bits (executables) when the archive was made on a Unix system.
	unz_file_info64 fi = { 0 };
	uint32_t uMode = 0;
	if (UNZ_OK == unzGetCurrentFileInfo64(hZip, &fi, NULL, 0, NULL, 0, NULL, 0) && 3 == (fi.version >> 8)) {
		uMode = (uint32_t)(fi.external_fa >> 16) & 0777;
	}

	if (UNZ_OK != unzOpenCurrentFile(hZip)) {
		return false;
	}

	FILE* fp = NULL;
	_fopen64(fp, strFile.c_str(), "wb");
	if (NULL == fp) {
		ZLog::ErrorV(">>> Zip: couldn't create %s (%s)\n", strFile.c_str(), strerror(errno ? errno : EIO));   // FASTSIGN (B22)
		unzCloseCurrentFile(hZip);
		return false;
	}

	bool bRet = true;
	int nWriteErr = 0;
	uint32_t uBufSize = 512 * 1024;
	char* pbuff = (char*)malloc(uBufSize);
	if (NULL != pbuff) {
		int32_t nReaded = unzReadCurrentFile(hZip, pbuff, uBufSize);
		while (nReaded > 0) {
			if ((size_t)nReaded != fwrite(pbuff, 1, (size_t)nReaded, fp)) {
				nWriteErr = errno ? errno : EIO;
				bRet = false;
				break;
			}
			nReaded = unzReadCurrentFile(hZip, pbuff, uBufSize);
		}
		if (nReaded < 0) {
			bRet = false;
		}
		free(pbuff);
	} else {
		bRet = false;
	}

	// FASTSIGN (B22): the last buffer is written on fclose; a full disk there left a short file and success.
	if (0 != fclose(fp) && 0 == nWriteErr) {
		nWriteErr = errno ? errno : EIO;
		bRet = false;
	}
	if (0 != nWriteErr) {
		ZLog::ErrorV(">>> Zip: couldn't write %s (%s)\n", strFile.c_str(), strerror(nWriteErr));
	}
	if (UNZ_CRCERROR == unzCloseCurrentFile(hZip)) {
		ZLog::ErrorV(">>> Zip: CRC mismatch: %s\n", strPath.c_str());
		bRet = false;
	}
#ifndef _WIN32
	if (bRet && 0 != uMode) {
		chmod(strFile.c_str(), (mode_t)(uMode | 0600));
	}
#endif
	return bRet;
}

static bool _IsPathSafe(const string& strPath)
{
	if (strPath.empty()) {
		return false;
	}

	string strNormalized = strPath;
	ZUtil::StringReplace(strNormalized, "\\", "/");
	if (strNormalized[0] == '/' || strNormalized[0] == '\\') {
		return false;
	}
#ifdef _WIN32
	// FASTSIGN: a drive letter or a stream there. Anywhere else it is an ordinary character, and apps use it.
	if (string::npos != strNormalized.find(':')) {
		return false;
	}
#endif

	size_t start = 0;
	size_t len = strNormalized.size();
	while (start < len) {
		size_t end = strNormalized.find('/', start);
		if (end == string::npos) {
			end = len;
		}
		size_t compLen = end - start;
		if (compLen == 2 && strNormalized[start] == '.' && strNormalized[start + 1] == '.') {
			return false;
		}
		start = end + 1;
	}
	return true;
}

static vector<string> SplitPath(const string& strPath)
{
	vector<string> arr;
	size_t start = 0;
	while (start <= strPath.size()) {
		size_t end = strPath.find('/', start);
		if (end == string::npos) {
			end = strPath.size();
		}
		arr.push_back(strPath.substr(start, end - start));
		start = end + 1;
	}
	return arr;
}

// FASTSIGN (B27): follows the archive's own links (no other links exist in a fresh extraction) from the link's
// folder. False if the walk ever leaves the app folder (the first two components, Payload/X.app), is absolute,
// or loops.
static bool LinkStaysInside(const map<string, string>& mapLinks, const string& strLink, const string& strTarget)
{
	vector<string> arrLink = SplitPath(strLink);
	if (arrLink.size() < 3 || strTarget.empty() || '/' == strTarget[0]) {
		return false;
	}
	vector<string> arrApp(arrLink.begin(), arrLink.begin() + 2);
	deque<string> todo(arrLink.begin(), arrLink.end() - 1);
	for (const string& c : SplitPath(strTarget)) {
		todo.push_back(c);
	}
	vector<string> cur;
	int nHops = 0;
	auto inside = [&]() {
		if (cur.size() < arrApp.size()) {
			return false;
		}
		return std::equal(arrApp.begin(), arrApp.end(), cur.begin());
	};
	bool bStarted = false;
	while (!todo.empty()) {
		string c = todo.front();
		todo.pop_front();
		if (c.empty() || "." == c) {
			continue;
		}
		if (".." == c) {
			if (cur.empty()) {
				return false;
			}
			cur.pop_back();
		} else {
			cur.push_back(c);
			string strCur;
			for (size_t i = 0; i < cur.size(); i++) {
				strCur += (i ? "/" : "") + cur[i];
			}
			map<string, string>::const_iterator it = mapLinks.find(strCur);
			if (it != mapLinks.end()) {
				if (++nHops > 40 || it->second.empty() || '/' == it->second[0]) {
					return false;
				}
				cur.pop_back();
				vector<string> arrNext = SplitPath(it->second);
				for (auto r = arrNext.rbegin(); r != arrNext.rend(); ++r) {
					todo.push_front(*r);
				}
			}
		}
		if (cur.size() >= arrApp.size()) {
			bStarted = true;
		}
		if (bStarted && !inside()) {
			return false;
		}
	}
	return inside();
}

static const char* MethodName(uint16_t m)
{
	switch (m) {
	case 1: return "shrink";
	case 6: return "implode";
	case 9: return "deflate64";
	case 12: return "bzip2";
	case 14: return "LZMA";
	case 93: return "zstd";
	case 95: return "xz";
	case 96: return "JPEG";
	case 97: return "WavPack";
	case 98: return "PPMd";
	case 99: return "AES";
	}
	return "an unknown";
}

bool Zip::_Extract(const char* zip_file, const char* output_folder, bool bPayloadOnly)
{
	string strRoot = output_folder;
	map<string, std::array<uint64_t, 3>> mapSeen;
	map<string, string> mapLinks;
	vector<string> arrLinks;
	bool bOK = _EnumZipItems(zip_file, [&](unzFile uFile, bool bFolder, const string& strPath, const void* pfi) {
		const unz_file_info64& fi = *(const unz_file_info64*)pfi;
		// FASTSIGN (B35): an IPA is Payload/ only (iTunesMetadata.plist, __MACOSX, SC_Info are left out).
		if (bPayloadOnly && "Payload" != strPath && 0 != strPath.rfind("Payload/", 0)) {
			ZLog::PrintV(">>> Zip: left out (not under Payload/): %s\n", strPath.c_str());
			return true;
		}
		if (!_IsPathSafe(strPath)) {
			ZLog::ErrorV(">>> Zip: Skipping unsafe path: %s\n", strPath.c_str());
			return true;
		}
		// FASTSIGN (B33): the same name twice is refused in strict mode (upstream let the last one win silently).
		// The same file again, byte for byte as far as its checksum can tell, is skipped.
		std::array<uint64_t, 3> arrFacts = { (uint64_t)fi.crc, (uint64_t)fi.uncompressed_size,
			(uint64_t)((3 == (fi.version >> 8) && S_IFLNK == ((fi.external_fa >> 16) & S_IFMT)) ? 1 : 0) };
		auto seen = mapSeen.emplace(strPath, arrFacts);
		if (!seen.second && !bFolder) {
			if (seen.first->second == arrFacts) {
				ZLog::PrintV(">>> Zip: left out a second copy of the same file: %s\n", strPath.c_str());
				return true;
			}
			ZLog::ErrorV(">>> Zip: the archive has this file twice: %s/%s\n", output_folder, strPath.c_str());
		}
		// FASTSIGN (B32): only STORE and deflate. Upstream wrote bzip2 data raw as the file and called deflate64
		// "not a zip".
		if (fi.flag & 1) {
			ZLog::ErrorV(">>> Zip: this entry is encrypted, which isn't supported: %s/%s\n", output_folder, strPath.c_str());
			return false;
		}
		if (!bFolder && 0 != fi.compression_method && Z_DEFLATED != fi.compression_method) {
			ZLog::ErrorV(">>> Zip: this entry uses %s compression (method %u), which isn't supported: %s/%s\n",
				MethodName((uint16_t)fi.compression_method), (unsigned)fi.compression_method, output_folder, strPath.c_str());
			return false;
		}
		uint32_t uMode = (3 == (fi.version >> 8)) ? (uint32_t)(fi.external_fa >> 16) : 0;
		if (!bFolder && S_IFLNK == (uMode & S_IFMT)) {
			// FASTSIGN (B27): read the target now, create the link once every file is out.
			if (fi.uncompressed_size == 0 || fi.uncompressed_size > PATH_MAX) {
				ZLog::ErrorV(">>> Zip: a symlink has no target or one that is too long: %s/%s\n", output_folder, strPath.c_str());
				return false;
			}
			if (UNZ_OK != unzOpenCurrentFile(uFile)) {
				return false;
			}
			char szTarget[PATH_MAX + 1] = { 0 };
			int n = unzReadCurrentFile(uFile, szTarget, PATH_MAX);
			if (UNZ_CRCERROR == unzCloseCurrentFile(uFile) || n <= 0 || (uint64_t)n != fi.uncompressed_size || strlen(szTarget) != (size_t)n) {
				ZLog::ErrorV(">>> Zip: a symlink is damaged: %s/%s\n", output_folder, strPath.c_str());
				return false;
			}
			if (bPayloadOnly) {
				mapLinks[strPath] = szTarget;
				arrLinks.push_back(strPath);
			} else {
				ZLog::WarnV(">>> Zip: left out a symlink: %s\n", strPath.c_str());
			}
			return true;
		}
		if (bFolder) {
			if (!ZFile::CreateFolderV("%s/%s", output_folder, strPath.c_str())) {
				return false;
			}
		} else {
			if (!_ReadFileFromZip(uFile, strPath, output_folder)) {
				return false;
			}
		}
		return true;
	});
	if (!bOK) {
		return false;
	}

	for (const string& strLink : arrLinks) {
		const string& strTarget = mapLinks[strLink];
		if (!LinkStaysInside(mapLinks, strLink, strTarget)) {
			ZLog::ErrorV(">>> Zip: this symlink points outside the app (%s): %s/%s\n", strTarget.c_str(), output_folder, strLink.c_str());
			return false;
		}
		string strFile = strRoot + "/" + strLink;
		string strFolder = strFile;
		ZFile::PathRemoveFileSpec(strFolder);
		if (!ZFile::CreateFolder(strFolder.c_str())) {
			return false;
		}
		if (0 != symlink(strTarget.c_str(), strFile.c_str())) {
			ZLog::ErrorV(">>> Zip: can't create this symlink (%s): %s\n", strerror(errno), strFile.c_str());
			return false;
		}
	}
	return true;
}

bool Zip::Extract(const char* zip_file, const char* output_folder, bool bPayloadOnly)
{
	ZFile::RemoveFolder(output_folder);
	if (!_Extract(zip_file, output_folder, bPayloadOnly)) {
		ZFile::RemoveFolder(output_folder);
		return false;
	}
	return true;
}
