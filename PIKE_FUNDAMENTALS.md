## Pike Language Essentials

### Critical Syntax Differences
```pike
// Array literals: ({ }) NOT [ ]
array(int) nums = ({ 1, 2, 3 });

// Mapping literals: ([ ]) NOT { }
mapping(string:int) data = ([ "key": 42 ]);

// Multisets (sets): (< >)
multiset(string) set = (< "a", "b" >);
```

### Files ARE Classes
**In Pike, each `.pike` file IS implicitly a class named after the file:**
```pike
// File: Person.pike - NO explicit class wrapper needed!
string name;
int age;
void create(string n, int a) { name = n; age = a; }

// Usage: object person = Person("Alice", 30);
```

Use explicit `class` definitions ONLY for nested/inner classes.

### Module System
- **`import`** is OPTIONAL - creates namespace shortcuts only
- Modules (`.pmod`) are automatically instantiated as **singleton objects**
- Use `.` prefix for module-relative references: `import .Device`
- Use `inherit` for class inheritance (place at top of file)

### Constructor & Destructor
```pike
// Constructor is ALWAYS called 'create' (not __init__)
void create(string name, void|int age) {
    this_program::name = name;  // Use this_program:: to disambiguate
    this_program::age = age || 18;
}

// Destructor called '_destruct'
void _destruct() { cleanup(); }
```

### Optional Parameters with `void|Type`
```pike
// void|Type means optional parameter
void connect(string url, void|int timeout) {
    // Use || for defaults, but check zero_type() to distinguish 0 from void
    int actual_timeout = timeout || 30;
    if (!zero_type(timeout)) { /* parameter was provided */ }
}
```

### Backend Mode (Event Loop)
**Return -1 from main() to enter asynchronous backend mode:**
```pike
int main() {
    setup_timers();
    setup_network();
    return -1;  // Enter backend event loop
}
```

## Code Style Guidelines

### Naming Conventions

| Type | Convention | Example |
|------|------------|---------|
| Constants | `UPPER_CASE` | `QOS_AT_MOST_ONCE`, `HISTORY_TYPE_INFO` |
| Classes | `PascalCase` | `FootLocker`, `HgFootLocker` |
| Variables | `snake_case` | `commit_queue`, `repository_state` |
| Functions | `snake_case` | `run_commit()`, `get_history()` |
| Protected members | `snake_case` | `protected string dir` |
| Module globals | `snake_case` | `message_registry` |

### Indentation & Formatting
- **2 spaces** for indentation (no tabs)
- Opening brace on same line: `void foo() {`
- Closing brace on its own line
- No trailing whitespace

### Type Annotations
Always use Pike type hints:
```pike
protected string host;
protected int(0..2) qos_level;    // Range types
protected int(0..1) dup_flag;
string|void get_optional();       // Nullable with void
array(string) paths;
mapping(string:object) footlockers;
```

### Error Handling
```pike
// Throw errors
throw(Error.Generic("Error message here"));

// Catch returns error object (not boolean)
mixed err = catch(operation());
if(err) {
    werror("Error: %s\n", Error.mkerror(err)->message());
}

// Logging - use werror() for stderr, write() for stdout
werror("Debug: %O\n", variable);
```

### String & Data Handling
```pike
// String formatting with sprintf()
string msg = sprintf("Status: %d, Data: %O\n", code, data);

// Multiline strings with #"
string doc = #"
  This is a
  multiline string
";

// String concatenation
string full = "Error: " + err + "\n";
```

### Conditional Compilation
```pike
#ifdef MQTT_DEBUG
#define DEBUG(X ...) werror("MQTT: " + X)
#else
#define DEBUG(X ...)
#endif

#if constant(Public.Protocols.MQTT)
// Code for when MQTT module is available
#endif
```

### Documentation Comments
```pike
//! Brief description of function
//!
//! @param param_name
//!   Description of parameter
//!
//! @note
//!   Important implementation note
```

### Visibility Modifiers
- `protected` - For internal methods/variables (default preference)
- `public` - Explicitly mark public API
- No modifier defaults to public

## Project Structure

```
quartermaster.pike          # Main entry point
MODULE/
  Application.pmod/          # Application modules
    module.pmod             # Module manifest
    Backgrounder.pike       # Daemon functionality
  Public.pmod/               # Public protocol modules
    Protocols.pmod/
      MQTT.pmod/            # MQTT protocol implementation
        module.pmod         # Constants & registry
        client.pike         # Client implementation
        Message.pike        # Base message class
        *.pike              # Message types
  FootLocker.pike           # Base footlocker class
  HgFootLocker.pike         # Mercurial implementation
  Config.pmod               # Config file parser
```

## Common Patterns

### Mapping Operations
```pike
mapping config = ([]);
config[key] = value;
mapping merged = config_defaults + config;  // Merge mappings
```

### Array Operations
```pike
array items = ({"a", "b", "c"});
array filtered = items - ({""});  // Remove empty strings
array doubled = numbers[*] * 2;   // Apply to all elements
```

### Thread Safety
Use `Thread.Farm` for background work:
```pike
protected Thread.Farm workers = Thread.Farm();
workers->set_max_num_threads(4);
workers->run_async(callback);
```

## Configuration

INI-style config files in `quartermaster.conf`:
```ini
[global]
control_socket=/tmp/quartermaster.sock

[footlocker_name]
dir=/path/to/sync
type=hg
source=ssh://hg@host/repo
comms_url=mqtt://user:pass@server
```

## Important Notes

1. **Always use `-M`** flag when running to include local module directories
2. **Use `werror()`** for errors/debug, `write()` for normal output
3. **Check for module availability** with `#if constant(Module.Name)`
4. **Protected by default** - use protected for internal APIs
5. **Type everything** - Pike has optional but recommended type hints
6. **Handle Mercurial** - Many operations interface with hg CLI
7. **Thread safety** - Background operations use Thread.Farm
8. **Array literals are `({ })`**, NOT `[ ]`
9. **Mapping literals are `([ ])`**, NOT `{ }`
10. **Import is optional** - modules are already singleton objects

## Common Pitfalls

- `catch` returns error object, not boolean: `mixed err = catch { ... }`
- Use `error()` to throw, not `throw`
- Constructor is `create()`, not `__init__()`
- `void|Type` means optional parameter
- `sscanf()` wildcards count in return value: `sscanf(s, "%d%*s", x)` returns 2
- Use `zero_type()` to distinguish void from 0: `if (!zero_type(value))`
