- The KVM backend's `mprotect` and `pkey_mprotect` with key -1 now apply one
  mapping at a time, as Linux does, so a range that crosses a hole or runs
  past the top of the user addresses keeps the protection Linux applied
  before it fails with `ENOMEM`, and an access refusal keeps what came
  before it too. The provider `AddressSpace::protect` contract says so
  instead of promising all or nothing, and the memory map the executor reports stays
  complete after such a call. A mapping the executor can't change at all,
  such as a retained shared page in a vfork child, is still refused by
  name.
