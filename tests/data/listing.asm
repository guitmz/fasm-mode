format ELF64 executable 3
entry start

macro exit code {
  mov edi, code
  mov eax, 60
  syscall
}

segment readable executable
start:
  mov rax, 1
  exit 0
