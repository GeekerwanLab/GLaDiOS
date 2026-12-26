#pragma once
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <wchar.h>
#define __declspec(s)
#define WINAPI
#define E_OUTOFMEMORY (-8)
#define S_OK 0
#define HEAP_ZERO_MEMORY 8
typedef int32_t HRESULT;
typedef int32_t LONG;
typedef pthread_rwlock_t SRWLOCK;
typedef wchar_t WCHAR;
typedef void *HMODULE;
#define SRWLOCK_INIT PTHREAD_RWLOCK_INITIALIZER
#define AcquireSRWLockExclusive pthread_rwlock_wrlock
#define AcquireSRWLockShared pthread_rwlock_rdlock
#define ReleaseSRWLockExclusive pthread_rwlock_unlock
#define ReleaseSRWLockShared pthread_rwlock_unlock
#define InterlockedIncrement(p) __atomic_add_fetch(p,1,__ATOMIC_SEQ_CST)
#define GetProcessHeap() NULL
#define HeapAlloc(heap,mode,n) ((mode)?calloc(1,n):malloc(n))
#define HeapFree(heap,flags,p) free(p)
static inline HMODULE GetModuleHandleA(const char *name){return !strcmp(name,"d3d12.dll")?(void *)0x123:NULL;}
static void *GetProcAddress(HMODULE m,const char *name);
