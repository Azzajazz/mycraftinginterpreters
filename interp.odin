package lox

import "base:runtime"

import "core:fmt"
import "core:os"
import "core:strings"

Native_Function :: distinct string

Function :: struct {
    ast: ^Ast_Function,
    enclosing_environment: ^Environment,
    this_binding: ^Instance,
}

Class :: struct {
    ast: ^Ast_Class,
    enclosing_environment: ^Environment,
}

Instance :: struct {
    class: ^Class,
    objects: map[string]Reference,
}

Object :: union {
    Function,
    Class,
    Instance,
}

Reference :: union {
    // These values are copied when referenced.
    string,
    f32,
    bool,
    Native_Function,

    // These values are not copied when referenced.
    ^Function,
    ^Class,
    ^Instance
}

get_type_name_from_ref :: proc(ref: Reference) -> string {
    switch v in ref {
    case nil:    return "nil"
    case string: return "string"
    case f32:    return "number"
    case bool:   return "bool"
    case ^Function, Native_Function: 
        return "function"
    case ^Class:
        return "class"
    case ^Instance:
        return v.class.ast.name
    }

    unreachable()
}

Environment_Flag :: enum {
    NoFree,
}

Environment :: struct {
    parent: ^Environment,
    children: [dynamic]^Environment,

    objects: map[string]Reference,

    flags: bit_set[Environment_Flag],
}

/*
delete_environment :: proc(env: ^Environment) {
    for child in env.children {
        if child == nil do continue
        delete_environment(child)
    }
    delete(env.children)

    delete(env.variables)
    delete(env.functions)

    // @Hack. We have to remove the child from the parent to avoid double frees, but
    // we can't just remove it because the previous recursive call may still be iterating
    // over the children of this environment's parent.
    if env.parent != nil {
        for &child in env.parent.children {
            if child == env {
                child = nil
                break
            }
        }
    }

    free(env)
}
*/

Interp :: struct {
    // @Temporary: We need the code for each file to live somewhere so that error messages make sense.
    // It's either here or on every AST node.
    // Eventually we will have to support multiple files, so this will have to change.
    file: ^Lox_File,

    current_environment: ^Environment,
    this_binding: ^Instance,

    // @Temporary? Linear allocator to store runtime constructed strings.
    strings_allocator: runtime.Allocator,
    object_allocator: runtime.Allocator,
}

make_environment :: proc(parent: ^Environment) -> ^Environment {
    // @Hack @Leak: Freeing environments is tricky in a non-managed language. Once we have a bytecode interpreter,
    // I hope that this problem will be easier because the concept of environments will probably disappear.
    // So, just use the temporary allocator for now and never free these.
    env := new(Environment, context.temp_allocator)
    env.children.allocator = context.temp_allocator
    env.objects.allocator = context.temp_allocator

    env.parent = parent
    if parent != nil {
        append(&parent.children, env)
    }

    return env
}

is_in_global_scope :: proc(interp: ^Interp) -> bool {
    return interp.current_environment.parent == nil
}

Lexical_Span :: struct {
    start: int,
    end: int,
}

report_error :: proc(file: ^Lox_File, span: Lexical_Span, format: string, args: ..any) {
    line_number, char_number := get_line_and_char(file.code, span.start)
    fmt.eprintf("%v(%v:%v) Error: ", file.path, line_number + 1, char_number + 1)
    fmt.eprintfln(format, ..args)

    // @Cleanup: Ewwwwwwww.
    first_line_start_index := span.start
    for first_line_start_index > 0 && file.code[first_line_start_index - 1] != '\n' {
        first_line_start_index -= 1
    }

    last_line_end_index := span.end
    for last_line_end_index < len(file.code) && file.code[last_line_end_index] != '\n' {
        last_line_end_index += 1
    }

    code_span := file.code[first_line_start_index:last_line_end_index]
    code_index_cursor := span.start
    
    // First line.
    line, line_ok := strings.split_lines_iterator(&code_span)
    assert(line_ok)
    fmt.eprintfln("    %v", line)
    fmt.eprint("    ")

    padding := code_index_cursor - first_line_start_index
    end_index_relative_to_line := span.end - first_line_start_index
    arrows := min(len(line), end_index_relative_to_line) - padding
    for _ in 0..<padding {
        fmt.eprint(" ")
    }
    for _ in 0..<arrows {
        fmt.eprint("^")
    }
    fmt.eprintln()

    code_index_cursor += arrows + 1 // + 1 to account for the newline.
    
    // The rest of the lines.
    for line in strings.split_lines_iterator(&code_span) {
        fmt.eprintfln("    %v", line)
        fmt.eprint("    ")
        for _ in 0..<min(span.end - code_index_cursor, len(line)) {
            fmt.eprint("^")
        }
        fmt.eprintln()

        code_index_cursor += len(line) + 1 // + 1 to account for the newline.
    }

    os.exit(1)
}

evaluate :: proc(interp: ^Interp, ast: ^Ast) -> (return_ref: Reference, did_return: bool) {
    #partial switch ast.type {
    case .Function:
        define_in_pool(interp, ast, &interp.current_environment.objects)

    case .Class:
        define_in_pool(interp, ast, &interp.current_environment.objects)

    case .Scope:
        scope := cast(^Ast_Scope)ast

        env := make_environment(interp.current_environment)
        interp.current_environment = env
        defer interp.current_environment = env.parent

        for child in scope.children {
            return_ref, did_return = evaluate(interp, child)
            if did_return do return return_ref, did_return
        }

    case .If:
        ast_if := cast(^Ast_If)ast

        condition_ref := evaluate_expression(interp, ast_if.condition)
        condition_is_true := convert_to_boolean(condition_ref)

        ref: Reference
        returned: bool
        if condition_is_true {
            ref, returned = evaluate(interp, ast_if.if_true)

        } else if ast_if.if_false != nil {
            ref, returned = evaluate(interp, ast_if.if_false)
        }
        if returned do return ref, returned

    case .While:
        ast_while := cast(^Ast_While)ast

        for {
            condition_ref := evaluate_expression(interp, ast_while.condition)

            condition_is_true := convert_to_boolean(condition_ref)
            if !condition_is_true do break

            // @Performance: If the body of the while is a block, then this will
            // create a new environment per iteration. We could probably reuse the same
            // environment.
            return_ref, did_return = evaluate(interp, ast_while.body)
            if did_return do return return_ref, did_return
        }

    case .For:
        ast_for := cast(^Ast_For)ast

        // Make an environment for the initializer variable.
        env := make_environment(interp.current_environment)
        interp.current_environment = env
        defer {
            // @Cleanup: I feel like we should always clean this up and skip the NoFree check?
            env := interp.current_environment
            interp.current_environment = env.parent
        }

        if ast_for.initializer != nil {
            evaluate(interp, ast_for.initializer)
        }

        for {
            if ast_for.condition != nil {
                condition_ref := evaluate_expression(interp, ast_for.condition)

                condition_is_true := convert_to_boolean(condition_ref)
                if !condition_is_true do break
            }

            // @Performance: If the body of the while is a block, then this will
            // create a new environment per iteration. We could probably reuse the same
            // environment.
            return_ref, did_return = evaluate(interp, ast_for.body)
            if did_return do return return_ref, did_return

            if ast_for.incrementer != nil {
                evaluate(interp, ast_for.incrementer)
            }
        }
    
    case .Print:
        ast_print := cast(^Ast_Print)ast
        ref := evaluate_expression(interp, ast_print.expr)
        switch v in ref {
            case nil:
                fmt.println("nil")
            case f32, string, bool:
                fmt.println(v)
            case ^Function:
                fmt.printfln("<fn %v>", v.ast.name)
            case Native_Function:
                fmt.printfln("<native fn %v>", v)
            case ^Class:
                fmt.printfln("<class %v>", v.ast.name)
            case ^Instance:
                fmt.printfln("<instance of %v>", v.class.ast.name)
        }

    case .VarDefinition:
        define_in_pool(interp, ast, &interp.current_environment.objects)

    case .Return:
        ast_return := cast(^Ast_Return)ast

        expr: Reference = nil
        if ast_return.expr != nil {
            expr = evaluate_expression(interp, ast_return.expr)
        }
        return expr, true

    case:
        if is_expression(ast) {
            evaluate_expression(interp, cast(^Ast_Expression)ast)
        } else {
            report_internal_error("Could not evaluate AST of type %v!", ast.type)
        }

    }

    return Reference{}, false
}

evaluate_expression :: proc(interp: ^Interp, expr: ^Ast_Expression, initialized_name := "") -> Reference {
    assert(is_expression(expr))
    #partial switch expr.type {
        case .Number:
            ast_number := cast(^Ast_Number)expr
            return ast_number.value

        case .String:
            ast_string := cast(^Ast_String)expr
            return ast_string.value

        case .Bool:
            ast_bool := cast(^Ast_Bool)expr
            return ast_bool.value

        case .Nil:
            return nil

        case .This:
            assert(interp.this_binding != nil)
            return interp.this_binding

        case .Negate:
            ast_negate := cast(^Ast_Negate)expr
            operand := evaluate_expression(interp, ast_negate.operand)

            op, op_is_num := operand.(f32)

            if !op_is_num {
                report_error(interp.file, expr.span, "The negation operator '-' can only be applied to a 'number'. Here, the argument has type '%v'.", get_type_name_from_ref(operand))
            }

            return -op

        case .Not:
            ast_not := cast(^Ast_Not)expr
            operand := evaluate_expression(interp, ast_not.operand)

            result := convert_to_boolean(operand)
            return !result

        case .And:
            ast_and := cast(^Ast_And)expr

            left := evaluate_expression(interp, ast_and.left)
            left_truthy := convert_to_boolean(left)
            if !left_truthy {
                return left;
            }

            // Evaluate `right` after checking truthiness of `left` to support short-circuiting.
            right := evaluate_expression(interp, ast_and.right)
            return right

        case .Or:
            ast_or := cast(^Ast_Or)expr

            left := evaluate_expression(interp, ast_or.left)
            left_truthy := convert_to_boolean(left)
            if left_truthy {
                return left;
            }

            // Evaluate `right` after checking truthiness of `left` to support short-circuiting.
            right := evaluate_expression(interp, ast_or.right)
            return right

        case .Plus:
            ast_plus := cast(^Ast_Plus)expr
            left := evaluate_expression(interp, ast_plus.left)
            right := evaluate_expression(interp, ast_plus.right)

            #partial switch l in left {
            case f32:
                if r, r_is_num := right.(f32); r_is_num {
                    return l + r
                }

            case string:
                if r, r_is_string := right.(string); r_is_string {
                    new_string := strings.concatenate([]string{l, r}, interp.strings_allocator)
                    return new_string
                }
            }

            report_error(interp.file, expr.span, "'+' can only be applied to two 'number's or two 'string's. Here, the left operand has type '%v' and the right operand has type '%v'.", get_type_name_from_ref(left), get_type_name_from_ref(right))

        case .Times:
            ast_times := cast(^Ast_Times)expr
            left := evaluate_expression(interp, ast_times.left)
            right := evaluate_expression(interp, ast_times.right)

            // @Incomplete: Implement multiplication for more types.
            left_num, left_is_num := left.(f32)
            right_num, right_is_num := right.(f32)
            if !left_is_num || !right_is_num {
                report_error(interp.file, expr.span, "'*' can only be applied to two 'number's. Here, the left operand has type '%v' and the right operand has type '%v'.", get_type_name_from_ref(left), get_type_name_from_ref(right))
            }

            return left_num * right_num

        case .Divide:
            ast_divide := cast(^Ast_Divide)expr
            left := evaluate_expression(interp, ast_divide.left)
            right := evaluate_expression(interp, ast_divide.right)

            // @Incomplete: Implement division for more types.
            left_num, left_is_num := left.(f32)
            right_num, right_is_num := right.(f32)
            if !left_is_num || !right_is_num {
                report_error(interp.file, expr.span, "'/' can only be applied to two 'number's. Here, the left operand has type '%v' and the right operand has type '%v'.", get_type_name_from_ref(left), get_type_name_from_ref(right))
            }

            return left_num / right_num

        case .Minus:
            ast_minus := cast(^Ast_Minus)expr
            left := evaluate_expression(interp, ast_minus.left)
            right := evaluate_expression(interp, ast_minus.right)

            // @Incomplete: Implement subtraction for more types.
            left_num, left_is_num := left.(f32)
            right_num, right_is_num := right.(f32)
            if !left_is_num || !right_is_num {
                report_error(interp.file, expr.span, "'-' can only be applied to two 'number's. Here, the left operand has type '%v' and the right operand has type '%v'.", get_type_name_from_ref(left), get_type_name_from_ref(right))
            }

            return left_num - right_num

        case .NotEqual:
            ast_equal := cast(^Ast_Equal)expr
            left := evaluate_expression(interp, ast_equal.left)
            right := evaluate_expression(interp, ast_equal.right)

            switch l in left {
            case nil:
                return right != nil

            case f32:
                r, r_is_num := right.(f32)
                return !r_is_num || l != r

            case string:
                r, r_is_string := right.(string)
                return !r_is_string || l != r

            case bool:
                r, r_is_bool := right.(bool)
                return !r_is_bool || l != r

            case ^Function, Native_Function:
                // @Audit: When does it make sense to compare functions not equal?
                return true

            case ^Class:
                // @Audit: When does it make sense to compare classes not equal?
                return true

            case ^Instance:
                // @Audit: When does it make sense to compare instances not equal?
                return true
            }

        case .Equal:
            ast_equal := cast(^Ast_Equal)expr
            left := evaluate_expression(interp, ast_equal.left)
            right := evaluate_expression(interp, ast_equal.right)

            switch l in left {
            case nil:
                return right == nil

            case f32:
                r, r_is_num := right.(f32)
                return r_is_num && l == r

            case string:
                r, r_is_string := right.(string)
                return r_is_string && l == r

            case bool:
                r, r_is_bool := right.(bool)
                return r_is_bool && l == r

            case ^Function, Native_Function:
                // @Audit: When does it make sense to compare functions equal?
                return false

            case ^Class:
                // @Audit: When does it make sense to compare classes equal?
                return false

            case ^Instance:
                // @Audit: When does it make sense to compare instances equal?
                return false
            }

        case .Less:
            ast_less := cast(^Ast_Less)expr
            left := evaluate_expression(interp, ast_less.left)
            right := evaluate_expression(interp, ast_less.right)

            left_num, left_is_num := left.(f32)
            right_num, right_is_num := right.(f32)
            if !left_is_num || !right_is_num {
                report_error(interp.file, expr.span, "'<' can only be applied to two 'number's. Here, the left operand has type '%v' and the right operand has type '%v'.", get_type_name_from_ref(left), get_type_name_from_ref(right))
            }

            return left_num < right_num

        case .LessEqual:
            ast_less_equal := cast(^Ast_LessEqual)expr
            left := evaluate_expression(interp, ast_less_equal.left)
            right := evaluate_expression(interp, ast_less_equal.right)

            left_num, left_is_num := left.(f32)
            right_num, right_is_num := right.(f32)
            if !left_is_num || !right_is_num {
                report_error(interp.file, expr.span, "'<=' can only be applied to two 'number's. Here, the left operand has type '%v' and the right operand has type '%v'.", get_type_name_from_ref(left), get_type_name_from_ref(right))
            }

            return left_num <= right_num

        case .Greater:
            ast_greater := cast(^Ast_Greater)expr
            left := evaluate_expression(interp, ast_greater.left)
            right := evaluate_expression(interp, ast_greater.right)

            left_num, left_is_num := left.(f32)
            right_num, right_is_num := right.(f32)
            if !left_is_num || !right_is_num {
                report_error(interp.file, expr.span, "'>' can only be applied to two 'number's. Here, the left operand has type '%v' and the right operand has type '%v'.", get_type_name_from_ref(left), get_type_name_from_ref(right))
            }

            return left_num > right_num

        case .GreaterEqual:
            ast_greater_equal := cast(^Ast_GreaterEqual)expr
            left := evaluate_expression(interp, ast_greater_equal.left)
            right := evaluate_expression(interp, ast_greater_equal.right)

            left_num, left_is_num := left.(f32)
            right_num, right_is_num := right.(f32)
            if !left_is_num || !right_is_num {
                report_error(interp.file, expr.span, "'>=' can only be applied to two 'number's. Here, the left operand has type '%v' and the right operand has type '%v'.", get_type_name_from_ref(left), get_type_name_from_ref(right))
            }

            return left_num >= right_num

        case .Var:
            ast_var := cast(^Ast_Var)expr

            // Native functions should always resolve.
            if ast_var.name == "clock" {
                return cast(Native_Function)ast_var.name
            }

            ref, ref_found := lookup_identifier(interp, ast_var.name, ast_var.hops_to_resolve)
            assert(ref_found)
            
            return ref^

        case .Call:
            ast_call := cast(^Ast_Call)expr

            identifier_ref := evaluate_expression(interp, ast_call.identifier_expr)

            #partial switch id in identifier_ref {
            case ^Function:
                if len(ast_call.args) != len(id.ast.params) {
                    report_error(interp.file, expr.span, "Function was called with the incorrect number of arguments. Expected %v arguments, got %v.", len(id.ast.params), len(ast_call.args))
                }

                old_env := interp.current_environment

                env := make_environment(id.enclosing_environment)

                // Bind the values of the arguments to the parameters in the body scope.
                for i in 0..<len(ast_call.args) {
                    ref := evaluate_expression(interp, ast_call.args[i])
                    env.objects[id.ast.params[i]] = ref
                }

                interp.this_binding = id.this_binding

                interp.current_environment = env
                defer interp.current_environment = old_env
                
                for child in id.ast.body.children {
                    ref, returned := evaluate(interp, child)
                    if returned do return ref
                }

                return nil

            case Native_Function:
                assert(id == "clock")
                return clock()

            case ^Class:
                instance := new(Instance, interp.object_allocator)
                // @Hack: Ideally we'd use a different allocator here.
                instance.objects.allocator = context.temp_allocator 
                instance.class = id

                // @Incomplete: Call custom constructor if it exists.
                for definition in id.ast.body.children {
                    ref := define_in_pool(interp, definition, &instance.objects)
                    if function, is_function := ref.(^Function); is_function {
                        function.this_binding = instance
                    }
                }

                return instance

            case:
                report_error(interp.file, expr.span, "Attempt to call an expression that is not a function or a class.")
            }

        case .Assign:
            ast_assign := cast(^Ast_Assign)expr

            #partial switch ast_assign.left.type {
            case .Var:
                left := cast(^Ast_Var)ast_assign.left

                ref_slot, ref_slot_found := lookup_identifier(interp, left.name, left.hops_to_resolve)
                assert(ref_slot_found)
                ref_slot^ = evaluate_expression(interp, ast_assign.right)

                return ref_slot^

            // @Cleanup: Can probably be unified with the PropertyAccess case below this one.
            case .PropertyAccess:
                ast_access := cast(^Ast_Property_Access)ast_assign.left

                access_left := evaluate_expression(interp, ast_access.left)
                access_left_instance, access_left_is_instance := access_left.(^Instance)
                if !access_left_is_instance {
                    report_error(interp.file, ast_access.left.span, "Accessing a property is only valid on instances of a class. Here, the left hand side has type %v.", get_type_name_from_ref(access_left))
                }

                assert(ast_access.right.type == .Var)
                access_right := cast(^Ast_Var)ast_access.right

                value := evaluate_expression(interp, ast_assign.right)
                access_left_instance.objects[access_right.name] = value
                return value
            }
            unreachable()

        case .PropertyAccess:
            ast_access := cast(^Ast_Property_Access)expr

            left := evaluate_expression(interp, ast_access.left)
            left_instance, left_is_instance := left.(^Instance)
            if !left_is_instance {
                report_error(interp.file, ast_access.left.span, "Accessing a property is only valid on instances of a class. Here, the left hand side has type %v.", get_type_name_from_ref(left))
            }

            assert(ast_access.right.type == .Var)
            right := cast(^Ast_Var)ast_access.right

            value, has_value := left_instance.objects[right.name]
            if !has_value {
                report_error(interp.file, right.span, "Property %v does not exist on this instance.", right.name);
            }
            return left_instance.objects[right.name]

        case:
            report_internal_error("AST type %v is not an expression type.", expr.type)
    }

    unreachable()
}

// @Unsafe! Don't hold onto the pointer to the Reference any longer than you need to, since it may
// get moved in memory by subsequent declarations causing the underlying variable map to resize.
lookup_identifier :: proc(interp: ^Interp, name: string, hops: int) -> (^Reference, bool) {
    env := interp.current_environment
    for _ in 0..<hops {
        // If we had to actually hop backwards, then we should not free this
        // environment when we exit it, since we can still access it from an
        // outer environment.
        // env.flags += {.NoFree}
        env = env.parent
    }

    ref, ref_found := &env.objects[name]
    return ref, ref_found
}

convert_to_boolean :: proc(ref: Reference) -> bool {
    #partial switch v in ref {
    case bool:
        return v
    case nil:
        return false
    case:
        return true
    }
}

define_in_pool :: proc(interp: ^Interp, definition: ^Ast, pool: ^map[string]Reference) -> Reference {
    assert(definition.type == .VarDefinition || definition.type == .Class || definition.type == .Function)
    #partial switch definition.type {
        case .VarDefinition:
            ast_var_def := cast(^Ast_Var_Definition)definition
            ref := evaluate_expression(interp, ast_var_def.value, ast_var_def.name)

            pool[ast_var_def.name] = ref
            return ref

        case .Function:
            ast_function := cast(^Ast_Function)definition

            function := new(Function, interp.object_allocator)
            function.ast = ast_function
            function.enclosing_environment = interp.current_environment

            pool[ast_function.name] = function
            return function

        case .Class:
            ast_class := cast(^Ast_Class)definition

            class := new(Class, interp.object_allocator)
            class.ast = ast_class
            class.enclosing_environment = interp.current_environment

            pool[ast_class.name] = class
            return class
    }

    unreachable()
}
