#+feature dynamic-literals

package lox

import "base:runtime"

import "core:fmt"
import "core:os"
import "core:reflect"
import "core:strconv"
import "core:strings"

// @TODO: Adding new AST nodes is error-prone and requires:
//   - adding an entry to Ast_Type
//   - defining the new AST structure
//   - adding the mapping to ast_types.
// Surely we can automate some of this?

// Source element
// |
// +-- Declaration
// |
// +-- Statement
//     |
//     +-- Expression

Ast_Type :: enum {
    // Declarations that are not statements:
    Function,
    Class,

    // Statements that are not expressions:
    VarDefinition,
    Scope,

    If,
    While,
    For,

    Print,
    Return,

    // Expressions:
    Number,
    String,
    Bool,
    Nil,
    This,
   
    Negate,
    Not,
    And,
    Or,

    Plus,
    Times,
    Minus,
    Divide,

    NotEqual,
    Equal,
    Less,
    LessEqual,
    Greater,
    GreaterEqual,

    Var,
    Call,
    Assign,
    PropertyAccess,
}

Ast :: struct {
    type: Ast_Type,

    file_name: string,

    span: Lexical_Span,
}

Ast_Declaration :: struct {
    using ast: Ast,
}

Ast_Function :: struct {
    using decl: Ast_Declaration,

    name: string,
    // @Memory @Cleanup :DynamicArrayInArena
    params: [dynamic]string,
    body: ^Ast_Scope,
}

Ast_Class :: struct {
    using decl: Ast_Declaration,

    name: string,
    body: ^Ast_Scope,
}

Ast_Statement :: struct {
    using ast: Ast,
}

Ast_Var_Definition :: struct {
    using stmt: Ast_Statement,

    name: string,
    value: ^Ast_Expression,
}

Ast_Scope :: struct {
    using stmt: Ast_Statement,

    parent: ^Ast_Scope,
    // @Memory @Cleanup :DynamicArrayInArena
    children: [dynamic]^Ast,
}

Ast_If :: struct {
    using stmt: Ast_Statement,

    condition: ^Ast_Expression,
    if_true: ^Ast_Statement,
    if_false: ^Ast_Statement, // nil if there is no 'else'.
}

Ast_While :: struct {
    using stmt: Ast_Statement,

    condition: ^Ast_Expression,
    body: ^Ast_Statement,
}

Ast_For :: struct {
    using stmt: Ast_Statement,

    // Using ^Ast here since the initializer can be a variable definition, which
    // is not an expression.
    initializer: ^Ast,
    condition: ^Ast_Expression,
    incrementer: ^Ast_Expression,
    body: ^Ast_Statement,
}

Ast_Print :: struct {
    using stmt: Ast_Statement,

    expr: ^Ast_Expression,
}

Ast_Return :: struct {
    using stmt: Ast_Statement,

    expr: ^Ast_Expression,
}

Ast_Expression :: struct {
    using stmt: Ast_Statement,
}

Ast_Number :: struct {
    using expr: Ast_Expression,

    value: f32,
}

Ast_String :: struct {
    using expr: Ast_Expression,

    value: string,
}

Ast_Bool :: struct {
    using expr: Ast_Expression,

    value: bool,
}

Ast_Nil :: struct {
    using expr: Ast_Expression,
}

Ast_This :: struct {
    using expr: Ast_Expression,
}

Ast_Unary_Operator :: struct {
    using expr: Ast_Expression,

    operand: ^Ast_Expression,
}

Ast_Negate :: distinct Ast_Unary_Operator
Ast_Not    :: distinct Ast_Unary_Operator

Ast_Binary_Operator :: struct {
    using expr: Ast_Expression,

    left: ^Ast_Expression,
    right: ^Ast_Expression,
}

Ast_And             :: distinct Ast_Binary_Operator
Ast_Or              :: distinct Ast_Binary_Operator
Ast_Plus            :: distinct Ast_Binary_Operator
Ast_Minus           :: distinct Ast_Binary_Operator
Ast_Times           :: distinct Ast_Binary_Operator
Ast_Divide          :: distinct Ast_Binary_Operator
Ast_Not_Equal       :: distinct Ast_Binary_Operator
Ast_Equal           :: distinct Ast_Binary_Operator
Ast_Less            :: distinct Ast_Binary_Operator
Ast_LessEqual       :: distinct Ast_Binary_Operator
Ast_Greater         :: distinct Ast_Binary_Operator
Ast_GreaterEqual    :: distinct Ast_Binary_Operator
Ast_Assign          :: distinct Ast_Binary_Operator
Ast_Property_Access :: distinct Ast_Binary_Operator

Ast_Var :: struct {
    using expr: Ast_Expression,

    name: string,

    // Ignored by the parser. Filled by the analyzer.
    hops_to_resolve: int,
}

Ast_Call :: struct {
    using expr: Ast_Expression,

    identifier_expr: ^Ast_Expression,
    // @Memory @Cleanup :DynamicArrayInArena
    args: [dynamic]^Ast_Expression,
}

ast_types := map[typeid]Ast_Type {
    Ast_Function = .Function,
    Ast_Class = .Class,

    Ast_Var_Definition = .VarDefinition,
    Ast_Scope = .Scope,
    Ast_If = .If,
    Ast_While = .While,
    Ast_For = .For,
    Ast_Print = .Print,
    Ast_Return = .Return,

    Ast_Assign = .Assign,
    Ast_Number = .Number,
    Ast_String = .String,
    Ast_Bool = .Bool,
    Ast_Nil = .Nil,
    Ast_This = .This,
    Ast_Negate = .Negate,
    Ast_Not = .Not,
    Ast_And = .And,
    Ast_Or = .Or,
    Ast_Plus = .Plus,
    Ast_Minus = .Minus,
    Ast_Times = .Times,
    Ast_Divide = .Divide,
    Ast_Not_Equal = .NotEqual,
    Ast_Equal = .Equal,
    Ast_Less = .Less,
    Ast_LessEqual = .LessEqual,
    Ast_Greater = .Greater,
    Ast_GreaterEqual = .GreaterEqual,
    Ast_Property_Access = .PropertyAccess,

    Ast_Var = .Var,
    Ast_Call = .Call,
}

// @Volatile: Must be kept in sync with Ast_Type.
is_expression :: proc(ast: ^Ast) -> bool {
    expression_min := cast(int)Ast_Type.Number
    return cast(int)ast.type >= expression_min
}

new_ast_node :: proc($T: typeid, span_start, span_end: int, parser: ^Parser) -> ^T {
    ast := new(T, parser.ast_allocator)
    ast.type = ast_types[T]

    ast.file_name = parser.file.path

    ast.span = Lexical_Span{span_start, span_end}
    
    // @Memory @Cleanup :DynamicArrayInArena
    // I don't really want to append using a linear allocator,
    // but it's difficult to clean up this memory otherwise. At some point we may
    // come up with a better memory allocation strategy, but for now this is the best
    // we can do.
    when T == Ast_Scope {
        ast.children.allocator = parser.ast_allocator
    }

    // @Memory @Cleanup :DynamicArrayInArena
    when T == Ast_Function {
        ast.params.allocator = parser.ast_allocator
    }

    // @Memory @Cleanup :DynamicArrayInArena
    when T == Ast_Call {
        ast.args.allocator = parser.ast_allocator
    }

    
    return ast
}

dump_indent :: proc(indent: int) {
    for _ in 0..<indent {
        fmt.print("  ")
    }
}

dump_ast :: proc(ast: ^Ast, indent := 0) {
    indent := indent

    enum_field, _ := reflect.enum_name_from_value(ast.type)
    fmt.printfln("%v(", enum_field)
    switch ast.type {
    case .Function:
        function := cast(^Ast_Function)ast

        dump_indent(indent)
        fmt.printfln("  name = %v", function.name)

        dump_indent(indent)
        fmt.println("  params = [")

        for param in function.params {
            dump_indent(indent + 2)
            fmt.println(param)
        }

        dump_indent(indent)
        fmt.println("  ]")

        dump_indent(indent)
        fmt.print("  body = ")

        dump_ast(function.body, indent + 1)

    case .Class:
        class := cast(^Ast_Class)ast

        dump_indent(indent)
        fmt.printfln("  name = %v", class.name)

        dump_indent(indent)
        fmt.print("  body = ")

        dump_ast(class.body, indent + 1)

    case .VarDefinition:
        var_def := cast(^Ast_Var_Definition)ast

        dump_indent(indent)
        fmt.printfln("  name = %v", var_def.name)

        dump_indent(indent)
        fmt.print("  value = ")

        dump_ast(var_def.value, indent + 1)

    case .Scope:
        scope := cast(^Ast_Scope)ast

        dump_indent(indent)
        fmt.println("  children = [")

        for child in scope.children {
            dump_indent(indent + 2)
            dump_ast(child, indent + 2)
        }

        dump_indent(indent)
        fmt.println("  ]")

    case .If:
        ast_if := cast(^Ast_If)ast

        dump_indent(indent)
        fmt.print("  condition = ")

        dump_ast(ast_if.condition, indent + 1)

        dump_indent(indent)
        fmt.print("  if_true = ")
        
        dump_ast(ast_if.if_true, indent + 1)

        if ast_if.if_false != nil {
            dump_indent(indent)
            fmt.print("  if_false = ")
            
            dump_ast(ast_if.if_false, indent + 1)
        }

    case .While:
        ast_while := cast(^Ast_While)ast

        dump_indent(indent)
        fmt.print("  condition = ")

        dump_ast(ast_while.condition, indent + 1)

        dump_indent(indent)
        fmt.print("  body = ")

        dump_ast(ast_while.body, indent + 1)

    case .For:
        ast_for := cast(^Ast_For)ast

        if ast_for.initializer != nil {
            dump_indent(indent)
            fmt.print("  precondition = ")

            dump_ast(ast_for.initializer, indent + 1)
        }

        if ast_for.condition != nil {
            dump_indent(indent)
            fmt.print("  condition = ")

            dump_ast(ast_for.condition, indent + 1)
        }

        if ast_for.incrementer != nil {
            dump_indent(indent)
            fmt.print("  postcondition = ")

            dump_ast(ast_for.incrementer, indent + 1)
        }

        dump_indent(indent)
        fmt.print("  body = ")

        dump_ast(ast_for.body, indent + 1)

    case .Print:
        print := cast(^Ast_Print)ast

        dump_indent(indent)
        fmt.print("  expr = ")

        dump_ast(print.expr, indent + 1)

    case .Return:
        ast_return := cast(^Ast_Return)ast

        if ast_return.expr != nil {
            dump_indent(indent)
            fmt.print("  expr = ")
            dump_ast(ast_return.expr, indent + 1)
        }

    case .Number:
        number := cast(^Ast_Number)ast

        dump_indent(indent)
        fmt.printfln("  value = %v", number.value)

    case .String:
        str := cast(^Ast_String)ast

        dump_indent(indent)
        fmt.printfln("  value = %v", str.value)

    case .Bool:
        boolean := cast(^Ast_Bool)ast

        dump_indent(indent)
        fmt.printfln("  value = %v", boolean.value)

    case .Nil:
        ast_nil := cast(^Ast_Nil)ast

        dump_indent(indent)
        fmt.println("  nil")

    case .This:
        ast_this := cast(^Ast_This)ast

        dump_indent(indent)
        fmt.println("  this")

    case .Negate: fallthrough
    case .Not:
        operator := cast(^Ast_Unary_Operator)ast

        dump_indent(indent)
        fmt.print("  operand = ")
        dump_ast(operator.operand, indent + 1)

    case .Assign: fallthrough
    case .And: fallthrough
    case .Or: fallthrough
    case .Plus: fallthrough
    case .Minus: fallthrough
    case .Times: fallthrough
    case .Divide: fallthrough
    case .NotEqual: fallthrough
    case .Equal: fallthrough
    case .Less: fallthrough
    case .LessEqual: fallthrough
    case .Greater: fallthrough
    case .GreaterEqual: fallthrough
    case .PropertyAccess:
        operator := cast(^Ast_Binary_Operator)ast

        dump_indent(indent)
        fmt.print("  left = ")
        dump_ast(operator.left, indent + 1)

        dump_indent(indent)
        fmt.print("  right = ")
        dump_ast(operator.right, indent + 1)

    case .Var:
        var := cast(^Ast_Var)ast

        dump_indent(indent)
        fmt.printfln("  name = %v", var.name)

    case .Call:
        call := cast(^Ast_Call)ast

        dump_indent(indent)
        fmt.print("  identifier_expr = ")

        dump_ast(call.identifier_expr, indent + 1)

        dump_indent(indent)
        fmt.println("  args = [")

        for arg in call.args {
            dump_indent(indent + 2)
            dump_ast(arg, indent + 2)
        }

        dump_indent(indent)
        fmt.println("  ]")
    }
    dump_indent(indent)
    fmt.println(")")

}

Parser :: struct {
    file: ^Lox_File,

    tokens: []Token,
    token_index: int,

    // Allocator for AST nodes (almost surely a linear allocator). We use this when calling
    // `new` on an AST node and allow dynamic arrays and maps to use the context allocator
    // since they are unfriendly to linear allocators.
    ast_allocator: runtime.Allocator,

    scopes: [dynamic]^Ast_Scope,
}

// @Cleanup: I don't think we need parser.scopes if we have a parent on the Ast_Scopes...
delete_parser :: proc(parser: Parser) {
    delete(parser.scopes)
}

consume_token :: proc(parser: ^Parser) -> Token {
    if parser.token_index >= len(parser.tokens) {
        return Token{type = .Eof}
    }

    token := parser.tokens[parser.token_index]
    parser.token_index += 1
    return token
}

next_token :: proc(parser: ^Parser) -> Token {
    if parser.token_index >= len(parser.tokens) {
        return Token{type = .Eof}
    }

    return parser.tokens[parser.token_index]
}

expect_token :: proc(parser: ^Parser, token_type: Token_Type, format: string, args: ..any) -> (token: Token, ok: bool) #optional_ok {
    token = consume_token(parser)

    if token.type == token_type {
        return token, true
    }

    // Everything underneath here is a failure case.
    had_error = true

    token_to_mark := token
    if token.type == .Eof {
        // Marking the current token (i.e. the EOF token) is not helpful here, since it's invisible.
        // Mark the previous token instead.
        assert(parser.token_index >= 2)
        token_to_mark = parser.tokens[parser.token_index - 2]
    }

    report_lex_error(parser.file, token_to_mark, format, ..args)
    return Token{}, false
}

skip_to_token :: proc(parser: ^Parser, token_type: Token_Type) {
    for parser.token_index < len(parser.tokens) && parser.tokens[parser.token_index].type != token_type {
        parser.token_index += 1
    }
    parser.token_index += 1
}

parse_all :: proc(parser: ^Parser) -> ^Ast_Scope {
    // @Cleanup: What scope?
    global_scope := new_ast_node(Ast_Scope, 0, 0, parser)
    append(&parser.scopes, global_scope)

    decl := parse_scope_entry(parser)
    for decl != nil {
        append(&global_scope.children, decl)
        decl = parse_scope_entry(parser)
    }

    pop(&parser.scopes)
    return global_scope
}

parse_scope_entry :: proc(parser: ^Parser) -> ^Ast {
    token := next_token(parser)

    if token.type == .Eof {
        return nil
    }

    #partial switch token.type {
    case .Var:
        var_def := parse_variable_definition(parser)
        expect_token(parser, .Semicolon, "Statements must be followed by a ';'.")
        return var_def


    case .Fun:
        consume_token(parser) // Consume the 'fun' keyword.
        name := expect_token(parser, .Identifier, "Function name must be a valid identifier.")

        function := new_ast_node(Ast_Function, token.code_index, name.code_index, parser)

        // @Cleanup: The error messages here aren't great...
        // Parse parameter list.
        parse_parameter_list(parser, function, &function.params)

        // :ExpectToken
        // @Cleanup
        token = next_token(parser)
        if token.type != .LeftBrace {
            // @Crash @Cleanup: report_error exits the program. We should recover and continue parsing instead.
            report_error(parser.file, get_token_span(parser.file, token), "A function body must be a scope. Expected '{{', but got '%v'.", get_token_code(parser.file, token))
        }
        body := parse_scope(parser)

        function.name = name.value
        function.body = body

        return function

    case .Class:
        consume_token(parser) // Consume the 'class' keyword.
        name := expect_token(parser, .Identifier, "Class name must be a valid identifier.")

        class := new_ast_node(Ast_Class, token.code_index, name.code_index, parser)

        // :ExpectToken
        // @Cleanup
        token = next_token(parser)
        if token.type != .LeftBrace {
            // @Crash @Cleanup: report_error exits the program. We should recover and continue parsing instead.
            report_error(parser.file, get_token_span(parser.file, token), "A function body must be a scope. Expected '{{', but got '%v'.", get_token_code(parser.file, token))
        }
        body := parse_scope(parser)

        class.name = name.value
        class.body = body

        return class

    case:
        return parse_statement(parser)
    }
}

parse_parameter_list :: proc(parser: ^Parser, ast: ^Ast, params: ^[dynamic]string) {
    parse_ok := true
    defer if !parse_ok {
        skip_to_token(parser, .RightParen)
    }

    _, parse_ok = expect_token(parser, .LeftParen, "Function parameters must begin with a '('.")
    if !parse_ok do return

    token := next_token(parser)
    if token.type != .RightParen {
        param: Token
        param, parse_ok = expect_token(parser, .Identifier, "Function parameters must be valid identifiers.")
        if !parse_ok do return
        append(params, param.value)

        token = next_token(parser)
        for token.type != .RightParen {
            if token.type == .Eof {
                report_error(parser.file, ast.span, "Reached end of file while parsing a parameter list.")
            }

            _, parse_ok = expect_token(parser, .Comma, "Function parameters must be separated with a ','")
            if !parse_ok do return

        param, parse_ok = expect_token(parser, .Identifier, "Function parameters must be valid identifiers.")
            if !parse_ok do return
            append(params, param.value)

            token = next_token(parser)
        }
    }
    consume_token(parser) // Consume the right paren.
}

parse_argument_list :: proc(parser: ^Parser, span: Lexical_Span, args: ^[dynamic]^Ast_Expression) {
    parse_ok := true
    defer if !parse_ok {
        skip_to_token(parser, .RightParen)
    }

    _, parse_ok = expect_token(parser, .LeftParen, "Function calls must contain their arguments in '(' and ')'.")
    if !parse_ok do return


    token := next_token(parser)
    if token.type != .RightParen {
        expr := parse_expression(parser)
        if expr == nil {
            // @Cleanup: Recoverable parsing errors.
            report_error(parser.file, span, "Arguments to functions must be expressions.")
        }
        append(args, expr)

        token = next_token(parser)
        for token.type != .RightParen {
            if token.type == .Eof {
                // @Cleanup: Recoverable parsing errors.
                report_error(parser.file, span, "Reached end of file while parsing a parameter list.")
            }

            _, token_ok := expect_token(parser, .Comma, "Arguments in function calls must be separated by ','.") 
            if !token_ok do skip_to_token(parser, .Comma)

            expr := parse_expression(parser)
            if expr == nil {
                // @Cleanup: Recoverable parsing errors.
                report_error(parser.file, span, "Arguments to functions must be expressions.")
            }
            append(args, expr)

            token = next_token(parser)
        }
    }
    consume_token(parser) // Consume the right paren.
}

parse_scope :: proc(parser: ^Parser) -> ^Ast_Scope {
    token := consume_token(parser) // Consume the left brace.
    assert(token.type == .LeftBrace)

    // @Cleanup: What scope?
    scope := new_ast_node(Ast_Scope, 0, 0, parser)
    scope.parent = parser.scopes[len(parser.scopes) - 1]
    append(&parser.scopes, scope)

    token = next_token(parser)
    for token.type != .RightBrace {
        if token.type == .Eof {
            // @Hack @Cleanup: We're using `scope` as the AST node here, for lack of something better.
            // This probably means we need a more general report_error function, or
            // at least separate report_interp_error and report_parse_error.
            report_error(parser.file, scope.span, "Reached end of file while parsing a scope.")
        }

        decl := parse_scope_entry(parser)
        append(&scope.children, decl)
        token = next_token(parser)
    }

    consume_token(parser) // Consume the right brace.

    pop(&parser.scopes)
    return scope
}

parse_variable_definition :: proc(parser: ^Parser) -> ^Ast_Var_Definition {
    var := consume_token(parser) // Consume the 'var' keyword.
    assert(var.type == .Var)

    name := expect_token(parser, .Identifier, "Variable names must be valid identifiers.")
    next := next_token(parser)

    value: ^Ast_Expression
    if next.type == .Equal {
        consume_token(parser) // Consume the 'equals'.
        value = parse_expression(parser)
    } else {
        value = cast(^Ast_Expression)new_ast_node(Ast_Nil, name.code_index,  name.code_index + len(name.value), parser)
    }

    var_def := new_ast_node(Ast_Var_Definition, var.code_index, value.span.end, parser)
    var_def.name = name.value
    var_def.value = value
    return var_def
}

parse_statement :: proc(parser: ^Parser) -> ^Ast_Statement {
    ast: ^Ast_Statement

    token := next_token(parser)

    #partial switch token.type {
        case .LeftBrace:
            scope := parse_scope(parser)
            // Early return here since we don't need a terminating semicolon.
            return scope

        case .If:
            consume_token(parser) // Consume the 'if' keyword.

            // :ExpectToken
            // @Cleanup: We can probably just use expect_token here. Lel.
            paren := consume_token(parser)
            if paren.type != .LeftParen {
                report_error(parser.file, get_token_span(parser.file, paren), "If conditions must be wrapped in parentheses. Expected '(', but got '%v'.", get_token_code(parser.file, paren))
            }

            condition := parse_expression(parser)

            // :ExpectToken
            // @Cleanup: We can probably just use expect_token here. Lel.
            paren = consume_token(parser)
            if paren.type != .RightParen {
                report_error(parser.file, get_token_span(parser.file, paren), "Expected ')', but got '%v'.", get_token_code(parser.file, paren))
            }

            if_true := parse_statement(parser)

            if_false: ^Ast_Statement

            maybe_else := next_token(parser)
            if maybe_else.type == .Else {
                consume_token(parser) // Consume the 'else' keyword.
                if_false = parse_statement(parser)
            }

            ast_if := new_ast_node(Ast_If, token.code_index, if_true.span.end, parser)
            ast_if.condition = condition
            ast_if.if_true = if_true
            ast_if.if_false = if_false

            // Early return here since we don't need a terminating semicolon.
            return ast_if

        case .While:
            consume_token(parser) // Consume the 'while' keyword.

            // :ExpectToken
            // @Cleanup: We can probably just use expect_token here. Lel.
            paren := consume_token(parser)
            if paren.type != .LeftParen {
                report_error(parser.file, get_token_span(parser.file, paren), "If conditions must be wrapped in parentheses. Expected '(', but got '%v'.", get_token_code(parser.file, paren))
            }

            condition := parse_expression(parser)

            // :ExpectToken
            // @Cleanup: We can probably just use expect_token here. Lel.
            paren = consume_token(parser)
            if paren.type != .RightParen {
                report_error(parser.file, get_token_span(parser.file, paren), "Expected ')', but got '%v'.", get_token_code(parser.file, paren))
            }

            body := parse_statement(parser)

            ast_while := new_ast_node(Ast_While, token.code_index, body.span.end, parser)
            ast_while.condition = condition
            ast_while.body = body

            // Early return here since we don't need a terminating semicolon.
            return ast_while

        case .For:
            consume_token(parser) // Consume the 'print' keyword.

            // :ExpectToken
            // @Cleanup: We can probably just use expect_token here. Lel.
            paren := consume_token(parser)
            if paren.type != .LeftParen {
                report_error(parser.file, get_token_span(parser.file, paren), "If conditions must be wrapped in parentheses. Expected '(', but got '%v'.", get_token_code(parser.file, paren))
            }

            // Initializer can be an expression or a variable definition.
            next := next_token(parser)
            initializer: ^Ast
            if next.type == .Var {
                initializer = parse_variable_definition(parser)
            } else if next.type != .Semicolon {
                initializer = parse_expression(parser)
            }
            expect_token(parser, .Semicolon, "Expected a semicolon after for loop precondition");

            next = next_token(parser)
            condition: ^Ast_Expression
            if next.type != .Semicolon {
                condition = parse_expression(parser)
            }
            expect_token(parser, .Semicolon, "Expected a semicolon after for loop condition");

            next = next_token(parser)
            incrementer: ^Ast_Expression
            if next.type != .RightParen {
                incrementer = parse_expression(parser)
            }

            // :ExpectToken
            // @Cleanup: We can probably just use expect_token here. Lel.
            paren = consume_token(parser)
            if paren.type != .RightParen {
                report_error(parser.file, get_token_span(parser.file, paren), "Expected ')', but got '%v'.", get_token_code(parser.file, paren))
            }

            body := parse_statement(parser)

            ast_for := new_ast_node(Ast_For, token.code_index, body.span.end, parser)
            ast_for.initializer = initializer
            ast_for.condition = condition
            ast_for.incrementer = incrementer
            ast_for.body = body

            // Early return here since we don't need a terminating semicolon.
            return ast_for

        case .Print:
            consume_token(parser) // Consume the 'print' keyword.
            expr := parse_expression(parser)

            print := new_ast_node(Ast_Print, token.code_index, expr.span.end, parser)
            print.expr = expr

            ast = print

        case .Return:
            consume_token(parser) // Consume the 'return' keyword.

            next := next_token(parser)
            expr: ^Ast_Expression
            span_end := token.code_index + get_token_length(parser.file, token)
            if next.type != .Semicolon {
                expr = parse_expression(parser)
                span_end = expr.span.end
            }

            ast_return := new_ast_node(Ast_Return, token.code_index, span_end, parser)
            ast_return.expr = expr

            ast = ast_return

        case:
            ast = parse_expression(parser)
    }

    expect_token(parser, .Semicolon, "Statements must be followed by a ';'.")
    return ast
}

Binary_Operator_Info :: struct {
    binding_power: int,
    associativity: enum {Left, Right},
}
binary_operator_infos := map[Token_Type]Binary_Operator_Info{
    .Equal = {10, .Right},
    .EqualEqual = {20, .Left},
    .BangEqual = {20, .Left},
    .Less = {30, .Left},
    .LessEqual = {30, .Left},
    .Greater = {30, .Left},
    .GreaterEqual = {30, .Left},
    .Or = {35, .Left},
    .And = {36, .Left},
    .Plus = {40, .Left},
    .Minus = {40, .Left},
    .Star = {50, .Left},
    .Slash = {50, .Left},
    .Dot = {60, .Left},
}

parse_expression :: proc(
    parser: ^Parser, left: ^Ast_Expression = nil, min_binding_power := -1
) -> ^Ast_Expression {
    left := left
    if left == nil {
        left = parse_expression_leaf(parser)
    }

    for {
        maybe_operator := next_token(parser)
        op_info, has_op_info := binary_operator_infos[maybe_operator.type]

        binding_power_is_small := op_info.binding_power < min_binding_power ||
            (op_info.associativity == .Left && op_info.binding_power <= min_binding_power)
            
        if !has_op_info || binding_power_is_small do return left
        consume_token(parser) // Actually consume the operator.

        leaf := parse_expression_leaf(parser)

        right: ^Ast_Expression
        if binding_power_is_small {
            right = leaf
        } else {
            right = parse_expression(parser, leaf, op_info.binding_power)
        }

        // @Incomplete: Parse all operator types.
        ast_operator: ^Ast_Binary_Operator
        #partial switch maybe_operator.type {
        case .And:
            ast_operator = cast(^Ast_Binary_Operator)new_ast_node(Ast_And, left.span.start, right.span.end, parser)
        case .Or:
            ast_operator = cast(^Ast_Binary_Operator)new_ast_node(Ast_Or, left.span.start, right.span.end, parser)
        case .Plus:
            ast_operator = cast(^Ast_Binary_Operator)new_ast_node(Ast_Plus, left.span.start, right.span.end, parser)
        case .Minus:
            ast_operator = cast(^Ast_Binary_Operator)new_ast_node(Ast_Minus, left.span.start, right.span.end, parser)
        case .Star:
            ast_operator = cast(^Ast_Binary_Operator)new_ast_node(Ast_Times, left.span.start, right.span.end, parser)
        case .Slash:
            ast_operator = cast(^Ast_Binary_Operator)new_ast_node(Ast_Divide, left.span.start, right.span.end, parser)
        case .Equal:
            ast_operator = cast(^Ast_Binary_Operator)new_ast_node(Ast_Assign, left.span.start, right.span.end, parser)
        case .BangEqual:
            ast_operator = cast(^Ast_Binary_Operator)new_ast_node(Ast_Not_Equal, left.span.start, right.span.end, parser)
        case .EqualEqual:
            ast_operator = cast(^Ast_Binary_Operator)new_ast_node(Ast_Equal, left.span.start, right.span.end, parser)
        case .Less:
            ast_operator = cast(^Ast_Binary_Operator)new_ast_node(Ast_Less, left.span.start, right.span.end, parser)
        case .LessEqual:
            ast_operator = cast(^Ast_Binary_Operator)new_ast_node(Ast_LessEqual, left.span.start, right.span.end, parser)
        case .Greater:
            ast_operator = cast(^Ast_Binary_Operator)new_ast_node(Ast_Greater, left.span.start, right.span.end, parser)
        case .GreaterEqual:
            ast_operator = cast(^Ast_Binary_Operator)new_ast_node(Ast_GreaterEqual, left.span.start, right.span.end, parser)
        }

        // @Hack @Workaround @Brittle
        // We would like to do this in the analyzer, but locations of parentheses is not information that
        // we store in the AST (there's really no need; the AST structure implies grouping of expressions).
        // Therefore, we have to handle this specific case for assignment in the parser:
        //
        // (a) = 5; <---- invalid.
        //
        // To avoid storing anything in the parser, we search backwards from the '=' until the first
        // non-space character. If it's a closing parenthesis, then no good. Throw an error.
        if maybe_operator.type == .Equal {
            index := maybe_operator.code_index - 1
            for index > 0 && strings.is_space(cast(rune)parser.file.code[index]) {
                index -= 1
            }
            if parser.file.code[index] == ')' {
                report_error(parser.file, left.span, "The left hand side of an assignment cannot be parenthesized.");
            }
        }

        assert(ast_operator != nil)
        ast_operator.left = left
        ast_operator.right = right
        left = ast_operator
    }

    return left
}

parse_expression_leaf :: proc(parser: ^Parser) -> ^Ast_Expression {
    token := consume_token(parser)

    if token.type == .Eof {
        return nil
    }

    expr: ^Ast_Expression
    if token.type == .LeftParen {
        expr = parse_expression(parser)
        expect_token(parser, .RightParen, "Unmatched parentheses. Expected a ')'.")
    } else {
        #partial switch token.type {
        case .Minus:
            operand := parse_expression_leaf(parser)
            negate := new_ast_node(Ast_Negate, token.code_index, operand.span.end, parser)
            negate.operand = operand
            expr = negate

        case .Bang:
            operand := parse_expression_leaf(parser)
            not := new_ast_node(Ast_Not, token.code_index, operand.span.end, parser)
            not.operand = operand
            expr = not

        case .Number:
            ast := new_ast_node(Ast_Number, token.code_index, token.code_index + len(token.value), parser)

            number, number_ok := strconv.parse_f32(token.value)
            assert(number_ok)
            ast.value = number
            expr = ast

        case .String:
            ast := new_ast_node(Ast_String, token.code_index, token.code_index + len(token.value) + 2, parser)
            ast.value = token.value
            expr = ast

        case .True:
            ast := new_ast_node(Ast_Bool, token.code_index, token.code_index + 4, parser)
            ast.value = true
            expr = ast

        case .False:
            ast := new_ast_node(Ast_Bool, token.code_index, token.code_index + 5,  parser)
            ast.value = false
            expr = cast(^Ast_Expression)ast

        case .Nil:
            ast := new_ast_node(Ast_Nil, token.code_index, token.code_index + 3,  parser)
            expr = ast

        case .This:
            ast := new_ast_node(Ast_This, token.code_index, token.code_index + 3,  parser)
            expr = ast

        case .Identifier:
            ast := new_ast_node(Ast_Var, token.code_index, token.code_index + len(token.value),  parser)
            ast.name = token.value
            expr = ast
        }
    }

    if expr == nil {
        report_error(parser.file, get_token_span(parser.file, token), "Expected an expression, but got '%v'.", get_token_code(parser.file, token))
    }

    // Since functions are first-class in Lox, a good number of arbitrary expressions 
    // can be called and calls can be chained, e.g. foo(bar)(baz). To support this, we
    // handle function calls after parsing the start of the expression.
    //
    // We technically know that some expressions cannot be called before trying to 
    // evaluate them (e.g. functions cannot be added together, so (foo + bar)(baz) is
    // known to be invalid at parsing time), but we defer these cases to the evaluator
    // for the sake of simplicity.

    // Property access is handled here too, since it has the same binding power as function calls.

    next := next_token(parser)
    for next.type == .LeftParen || next.type == .Dot {
        if next.type == .LeftParen {
            call := new_ast_node(Ast_Call, token.code_index, 0 /* To be filled in later */, parser)

            parse_argument_list(parser, get_token_span(parser.file, token), &call.args)

            // @Temporary @Hack.
            call.span.end = parser.tokens[parser.token_index].code_index
            call.identifier_expr = expr

            expr = call
        } else {
            consume_token(parser) // Consume the '.'
            ident := expect_token(parser, .Identifier, "The right hand side of a property access must be a single identifier.");

            right := new_ast_node(Ast_Var, ident.code_index, ident.code_index + len(ident.value),  parser)
            right.name = ident.value

            access := new_ast_node(Ast_Property_Access, expr.span.start, right.span.start, parser)
            access.left = expr
            access.right = right

            expr = access
        }

        next = next_token(parser)
    }

    return expr
}
