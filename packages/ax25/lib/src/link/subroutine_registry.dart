import 'package:ax25sdl/ax25sdl.dart';

import 'event.dart';
import 'guard_evaluator.dart';
import 'loop_executor.dart';
import 'transition_context.dart';

/// Registry of SDL subroutines, walking the generated subroutine tables.
final class DefaultSubroutineRegistry implements SubroutineInvoker {
  DefaultSubroutineRegistry({
    List<SubroutinesPage> pages = const <SubroutinesPage>[],
  }) {
    for (final page in pages) {
      for (final spec in page.subroutines) {
        _specs[spec.name] = spec;
      }
    }
  }

  final Map<String, SubroutineSpec> _specs = <String, SubroutineSpec>{};
  SdlActionExecutor? _dispatcher;
  GuardEvaluator? _guards;

  void wire(SdlActionExecutor dispatcher, GuardEvaluator guards) {
    _dispatcher = dispatcher;
    _guards = guards;
  }

  @override
  void invoke(String name, TransitionContext tx) {
    String canonical = switch (name) {
      'Select_T1_Value' => 'Select_T1',
      'Check_Need_For_Response' => 'Check_Need_for_Response',
      'Enquiry_Response_F_1' || 'Enquiry Response (F = 1)' => 'Enquiry_Response',
      'Enquiry_Response_F_0' || 'Enquiry Response (F = 0)' => 'Enquiry_Response',
      'N(r) Recovery' || 'N(r) Error Recovery' => 'N_r_Error_Recovery',
      'Transmit Enquiry' || 'Transmit Enquery' => 'Transmit_Enquiry',
      'Invoke Retransmission' => 'Invoke_Retransmission',
      'Establish Data Link' => 'Establish_Data_Link',
      'UI Check' => 'UI_Check',
      'Check I Frame Acknowledged' => 'Check_I_Frame_Acknowledged',
      'Initiate Classes of Procedures Negotiation' => 'Initiate_COP_Negotiation',
      'Classes of Procedures Negotiation Response' => 'COP_Negotiation_Response',
      'Complete Classes of Procedures Negotiation' => 'Complete_COP_Negotiation',
      'Initiate Optional Functions Negotiation' => 'Initiate_OF_Negotiation',
      'Optional Functions Negotiation Response' => 'OF_Negotiation_Response',
      'Complete Optional Functions Negotiation' => 'Complete_OF_Negotiation',
      'Initiate N1 Negotiation' => 'Initiate_N1_Notification',
      'N1 Negotiation Response' => 'N1_Notification_Response',
      'Complete N1 Negotiation' => 'Complete_N1_Notification',
      'Initiate Window Negotiation' => 'Initiate_Window_Notification',
      'Window Negotiation Response' => 'Window_Notification_Response',
      'Complete Window Negotiation' => 'Complete_Window_Notification',
      'Initiate Retry Negotiation' => 'Initiate_Retry_Notification',
      'Retry Negotiation Response' => 'Retry_Notification_Response',
      'Complete Retry Negotiation' => 'Complete_Retry_Notification',
      'Initiate T1 Negotiation' => 'Initiate_T1_Negotiation',
      'T1 Negotiation Response' => 'T1_Negotiation_Response',
      'Complete T1 Negotiation' => 'Complete_T1_Negotiation',
      'Frame Received' => 'Frame_Received',
      'Finish Current Transmission' => 'Finish_Current_Transmission',
      'Queue Event' => 'Queue_Event',
      _ => name,
    };
    bool? forcePf;
    if (name == 'Enquiry_Response_F_1' || name == 'Enquiry Response (F = 1)') {
      forcePf = true;
    } else if (name == 'Enquiry_Response_F_0' || name == 'Enquiry Response (F = 0)') {
      forcePf = false;
    }
    final spec = _specs[canonical];
    if (spec == null) {
      throw SdlTableException(
        SdlTableErrorKind.unknownSubroutine,
        'subroutine call $name does not match any subroutine (tried $canonical)',
      );
    }
    if (forcePf != null) {
      tx.pending.pfBit = forcePf;
    }
    _walk(spec, tx);
  }

  void _walk(SubroutineSpec spec, TransitionContext tx) {
    final dispatcher = _dispatcher;
    final guards = _guards;
    if (dispatcher == null || guards == null) {
      throw StateError('subroutine registry is not wired');
    }
    final matching = spec.paths.where((path) => guards.evaluate(path.guard)).toList();
    if (matching.isEmpty) {
      throw SdlTableException(
        SdlTableErrorKind.noSubroutinePath,
        'subroutine ${spec.name}: no path guard matched',
      );
    }
    if (matching.length > 1) {
      throw SdlTableException(
        SdlTableErrorKind.ambiguousSubroutinePath,
        'subroutine ${spec.name}: ${matching.length} paths match (${matching.map((p) => p.id).join(', ')})',
      );
    }
    final path = matching.single;
    executeWithLoops(path.actions, path.loops, dispatcher, guards, tx, 'subroutine:${spec.name}');
  }
}

/// Subroutine pages for the data link machine.
List<SubroutinesPage> dataLinkSubroutinePages() => <SubroutinesPage>[dataLinkSubroutines];

/// Subroutine pages for the management data link machine.
List<SubroutinesPage> managementDataLinkSubroutinePages() => <SubroutinesPage>[
      managementDataLinkClassesOfProceduresNegotiationSubroutines,
      managementDataLinkN1NegotiationSubroutines,
      managementDataLinkOptionalFunctionsSubroutines,
      managementDataLinkRetryNotificationSubroutines,
      managementDataLinkT1NegotiationSubroutines,
      managementDataLinkWindowNegotiationSubroutines,
    ];

/// Subroutine pages for the link multiplexer machine.
List<SubroutinesPage> linkMuxSubroutinePages() => <SubroutinesPage>[linkMuxSubroutines];
