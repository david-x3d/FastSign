#pragma once

#include "common.h"

class Zip
{
public:
	
	// FASTSIGN: bPayloadOnly (B35) keeps only Payload/ in and out; symlinks (B27) are created on extraction only then.
	static bool Archive(const string& strFolder, const string& strZipFile, int nZipLevel, bool bPayloadOnly = false);
	static bool Extract(const char* zip_file, const char* output_folder, bool bPayloadOnly = false);

private:
	typedef function<bool(void* hFile, bool bFolder, const string& strPath, const void* pFileInfo)> enum_zip_items_callback;

private:
	static bool _EnumZipItems(const char* zip_file, enum_zip_items_callback callback);
	static bool _ReadFileFromZip(void* hZip, const string& strPath, const string& strRootFolder);
	static bool _Extract(const char* zip_file, const char* output_folder, bool bPayloadOnly);
	static bool _WriteLinkToZip(void* hZip, const string& strFile, const string& strRelativePath);
	static bool _WriteFileToZip(void* hZip, const string& strFile, const string& strRootFolder, int zip_level);
	static bool _CreateFolderToZip(void* hZip, const string& strFolder, const string& strRootFolder, int zip_level);
	static void GetModificationTime(const char* path, void* zi);
};
