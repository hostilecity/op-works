# The console's access policies: access_<name>.tf files, one per instance that exposes ports, is granted access, or
# reaches an OPNsense alias (ACCESS-POLICIES, ACCESS-EGRESS, ADR 0016), each a call of modules/access. Every OPNsense
# object they make is an opw_ alias or an "opw <name> ..." rule, and nothing else in OPNsense is read or changed.
# Hand-made rules stay the owner's.
